import CLibFreenect
import CoreMedia
import Foundation
import os
import ZorkoShared

private let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "kinect")

public enum KinectVideoMode: String, CaseIterable, Sendable, Codable {
    case color
    case infrared

    public var title: String { self == .color ? "Цвет" : "ИК" }
}

/// Kinect для Xbox 360 через libfreenect: только видеопоток (цвет 640×480 или ИК 640×488 → 640×480),
/// плюс мотор наклона и светодиод.
///
/// Все вызовы libfreenect идут с одного собственного потока: библиотека не потокобезопасна.
/// Уроки этапа 0.0:
/// - открываем `CAMERA | MOTOR` (на 1473 мотор находится через камеру); если не открылось — только камеру,
///   мотор недоступен, его можно попробовать снова через `retryMotor()`;
/// - запуск с повторами, сторож «нет кадров 2 с» перезапускает поток, после обрыва USB ждём устройство;
/// - новый запуск ждёт, пока прежний полностью закроет устройство (иначе аудиочасть с мотором
///   может не захватиться при быстром переключении Kinect → вебка → Kinect);
/// - если мотор не захватился, Kinect сам переоткрывается ещё до двух раз;
/// - светодиод — индикатор записи (`KinectIndicator`), при закрытии возвращается в зелёный.
public final class KinectSource: CaptureSource, @unchecked Sendable {
    public static let tiltRange: ClosedRange<Double> = -27 ... 27

    private let policy: RetryPolicy
    private let lock = NSLock()
    private let wakeup = NSCondition()
    /// Держит поток Kinect всё время его работы: следующий запуск ждёт полного закрытия прежнего.
    private let sessionLock = NSLock()

    // Под `lock`.
    private var handler: CaptureHandler?
    private var thread: Thread?
    private var stopRequested = false
    /// Номер запуска: поток прежнего запуска, увидев чужой номер, завершается.
    private var generation = 0
    private var desiredMode: KinectVideoMode
    private var pendingTilt: Double?
    private var indicator: KinectIndicator = .idle
    private var motorRetryRequested = false

    // Только на потоке Kinect.
    private var lastFrameAt: TimeInterval?
    private var reportedRunning = false
    private var autoMotorRetries = 0
    private var indicatorDriver = KinectIndicatorDriver()
    private let pool = PixelBufferPool(width: 640, height: 480)

    /// Доступен ли мотор (и светодиод). Вызывается на потоке Kinect.
    public var onMotorAvailability: (@Sendable (Bool) -> Void)?

    public init(mode: KinectVideoMode = .color, policy: RetryPolicy = .kinect) {
        self.desiredMode = mode
        self.policy = policy
    }

    deinit {
        stop()
    }

    // MARK: - Управление (с любого потока)

    public var mode: KinectVideoMode {
        get { lock.withLock { desiredMode } }
        set { lock.withLock { desiredMode = newValue } }
    }

    public func setTilt(degrees: Double) {
        let clamped = min(max(degrees, Self.tiltRange.lowerBound), Self.tiltRange.upperBound)
        lock.withLock { pendingTilt = clamped }
    }

    /// Индикатор записи на светодиоде; применяется, пока мотор (и светодиод) доступен.
    public func setIndicator(_ indicator: KinectIndicator) {
        lock.withLock {
            guard self.indicator != indicator else {
                return
            }
            log.notice("indicator \(String(describing: indicator), privacy: .public)")
            self.indicator = indicator
        }
    }

    /// Остановить и дождаться закрытия устройства (при выходе из приложения: вернуть светодиод в зелёный).
    public func stopAndWait(timeout: TimeInterval) {
        stop()
        if sessionLock.lock(before: Date(timeIntervalSinceNow: timeout)) {
            sessionLock.unlock()
        }
    }

    /// Переоткрыть Kinect вместе с мотором (если в прошлый раз мотор не захватился).
    public func retryMotor() {
        lock.withLock { motorRetryRequested = true }
    }

    public func start(handler: CaptureHandler) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        guard thread == nil else {
            return
        }
        stopRequested = false
        generation += 1
        let myGeneration = generation
        log.notice("start, generation \(myGeneration)")
        let thread = Thread { [self] in run(generation: myGeneration) }
        thread.name = "Kinect"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    public func stop() {
        lock.withLock {
            log.notice("stop, generation \(self.generation)")
            stopRequested = true
            thread = nil
        }
        wakeup.broadcast()
    }
}

// MARK: - Private

private extension KinectSource {
    /// Поток Kinect хранит номер своего запуска в threadDictionary.
    var isStopping: Bool {
        let mine = Thread.current.threadDictionary["zorko.kinect.generation"] as? Int
        return lock.withLock { stopRequested || mine != generation }
    }

    func emit(_ state: CaptureState) {
        let handler = lock.withLock { self.handler }
        handler?.state(state)
    }

    /// Пауза, которую прерывает `stop()`.
    func pause(_ seconds: TimeInterval) {
        guard seconds > 0 else {
            return
        }
        let deadline = Date(timeIntervalSinceNow: seconds)
        wakeup.lock()
        while !isStopping, Date() < deadline {
            _ = wakeup.wait(until: deadline)
        }
        wakeup.unlock()
    }

    enum SessionEnd {
        case stopped
        /// Не удалось запустить или кадры так и не пошли.
        case failed
        /// Kinect не найден на USB.
        case noDevice
        /// Работал и оборвался (сторож, обрыв USB): пробуем сразу заново.
        case lost
        /// Переоткрытие по просьбе (повтор мотора), не считается неудачей.
        case reopen
    }

    static let maxAutoMotorRetries = 2
    /// Сколько ждать после старта видео, прежде чем переоткрыть Kinect ради мотора.
    static let autoMotorRetryDelay: TimeInterval = 3

    func run(generation: Int) {
        Thread.current.threadDictionary["zorko.kinect.generation"] = generation
        if !sessionLock.try() {
            log.notice("generation \(generation): waiting for the previous session to close")
            sessionLock.lock()
        }
        defer { sessionLock.unlock() }
        autoMotorRetries = 0
        var attempt = 1
        while !isStopping {
            let waiting = policy.isWaitingForDevice(beforeAttempt: attempt)
            if attempt > 1 {
                if waiting {
                    emit(.waitingForDevice)
                }
                pause(policy.delay(beforeAttempt: attempt))
            }
            if isStopping {
                break
            }
            if !waiting {
                emit(.starting(attempt: attempt))
            }
            guard let next = Self.nextAttempt(after: session(), current: attempt) else {
                break
            }
            attempt = next
        }
        // Если уже идёт новый запуск, его состояние не перебиваем.
        if lock.withLock({ self.generation == generation }) {
            emit(.stopped)
        }
    }

    /// Номер следующей попытки после завершения сессии; nil — остановлены.
    static func nextAttempt(after end: SessionEnd, current: Int) -> Int? {
        switch end {
        case .stopped:
            nil
        case .failed, .noDevice:
            current + 1
        case .lost:
            2
        case .reopen:
            1
        }
    }

    /// Открытое устройство: камера всегда, мотор и светодиод — если захватились.
    struct OpenedDevice {
        let device: OpaquePointer
        let motorAvailable: Bool
    }

    func session() -> SessionEnd {
        var ctxOut: OpaquePointer?
        guard freenect_init(&ctxOut, nil) >= 0, let ctx = ctxOut else {
            log.error("freenect_init failed")
            return .failed
        }
        defer { freenect_shutdown(ctx) }
        freenect_set_log_level(ctx, FREENECT_LOG_ERROR)

        let opened: OpenedDevice
        switch openDevice(ctx) {
        case .success(let device):
            opened = device
        case .failure(let failure):
            return failure.end
        }
        lock.withLock { motorRetryRequested = false }
        if opened.motorAvailable {
            autoMotorRetries = 0
        }
        indicatorDriver = KinectIndicatorDriver()
        onMotorAvailability?(opened.motorAvailable)
        let end = stream(ctx: ctx, opened: opened)
        if opened.motorAvailable {
            indicatorDriver.reset(device: opened.device)
        }
        freenect_close_device(opened.device)
        log.notice("closed, end \(String(describing: end), privacy: .public)")
        onMotorAvailability?(false)
        return end
    }

    struct OpenFailure: Error {
        let end: SessionEnd
    }

    /// Открывает `CAMERA | MOTOR`, а если не вышло — только камеру (чаще всего мешает Chrome,
    /// держащий аудиочасть; камера при этом обычно открывается).
    func openDevice(_ ctx: OpaquePointer) -> Result<OpenedDevice, OpenFailure> {
        let motorFlag = FREENECT_DEVICE_MOTOR.rawValue
        let cameraFlag = FREENECT_DEVICE_CAMERA.rawValue
        freenect_select_subdevices(ctx, freenect_device_flags(rawValue: motorFlag | cameraFlag))
        guard freenect_num_devices(ctx) > 0 else {
            log.info("Kinect not found")
            return .failure(OpenFailure(end: .noDevice))
        }
        var devOut: OpaquePointer?
        let status = freenect_open_device(ctx, &devOut, 0)
        if status >= 0, let dev = devOut {
            // На 1473 мотор и светодиод работают через аудиочасть: libfreenect возвращает
            // CAMERA | AUDIO без флага MOTOR (проверено: enabled = 6, светодиод переключается).
            let motorOrAudio = motorFlag | FREENECT_DEVICE_AUDIO.rawValue
            let enabled = freenect_enabled_subdevices(ctx).rawValue
            let motor = enabled & motorOrAudio != 0
            log.notice("opened CAMERA|MOTOR, enabled subdevices \(enabled), motor \(motor)")
            return .success(OpenedDevice(device: dev, motorAvailable: motor))
        }
        log.notice("open CAMERA|MOTOR failed (\(status)), retrying camera only")
        devOut = nil
        freenect_select_subdevices(ctx, freenect_device_flags(rawValue: cameraFlag))
        guard freenect_open_device(ctx, &devOut, 0) >= 0, let dev = devOut else {
            log.error("open CAMERA failed")
            return .failure(OpenFailure(end: .failed))
        }
        log.notice("opened CAMERA only, motor unavailable")
        return .success(OpenedDevice(device: dev, motorAvailable: false))
    }

    /// Состояние запущенного видеопотока внутри сессии.
    struct StreamState {
        var mode: KinectVideoMode
        var startedAt = ProcessInfo.processInfo.systemUptime
        var gotFrames = false
    }

    func stream(ctx: OpaquePointer, opened: OpenedDevice) -> SessionEnd {
        let dev = opened.device
        freenect_set_user(dev, Unmanaged.passUnretained(self).toOpaque())
        freenect_set_video_callback(dev) { dev, data, _ in
            guard let dev, let data, let user = freenect_get_user(dev) else {
                return
            }
            Unmanaged<KinectSource>.fromOpaque(user).takeUnretainedValue().handleVideo(dev: dev, data: data)
        }

        var state = StreamState(mode: mode)
        guard startVideo(dev, mode: state.mode) else {
            log.error("start video failed, mode \(state.mode.rawValue, privacy: .public)")
            return .failed
        }
        log.notice("video started, mode \(state.mode.rawValue, privacy: .public), motor \(opened.motorAvailable)")

        while true {
            var timeout = timeval(tv_sec: 0, tv_usec: 100_000)
            if isStopping {
                freenect_stop_video(dev)
                return .stopped
            }
            if freenect_process_events_timeout(ctx, &timeout) < 0 {
                log.error("process_events error, got frames \(state.gotFrames)")
                return state.gotFrames ? .lost : .failed
            }
            if lastFrameAt != nil {
                state.gotFrames = true
            }
            if let end = applyRequests(opened: opened, state: &state) ?? checkWatchdog(dev, state: state) {
                return end
            }
        }
    }

    /// Смена режима, наклон, светодиод и повтор мотора — всё на потоке Kinect.
    func applyRequests(opened: OpenedDevice, state: inout StreamState) -> SessionEnd? {
        let dev = opened.device
        let now = ProcessInfo.processInfo.systemUptime
        let (wantedMode, tilt, indicator, reopen) = lock.withLock {
            () -> (KinectVideoMode, Double?, KinectIndicator, Bool) in
            defer { pendingTilt = nil }
            return (desiredMode, pendingTilt, self.indicator, motorRetryRequested)
        }
        if wantedMode != state.mode {
            let oldMode = state.mode
            log.notice("mode \(oldMode.rawValue, privacy: .public) -> \(wantedMode.rawValue, privacy: .public)")
            freenect_stop_video(dev)
            state.mode = wantedMode
            guard startVideo(dev, mode: state.mode) else {
                return .failed
            }
            state.startedAt = now
        }
        guard opened.motorAvailable else {
            return motorReopen(requested: reopen, state: state, now: now, device: dev)
        }
        if let tilt {
            let result = freenect_set_tilt_degs(dev, tilt)
            log.info("tilt \(tilt) -> \(result)")
        }
        indicatorDriver.set(indicator, device: dev, now: now)
        indicatorDriver.tick(device: dev, now: now)
        return nil
    }

    /// Мотор не захватился: переоткрыть Kinect по кнопке «Повторить» или сами, пока не исчерпаны попытки.
    func motorReopen(requested: Bool, state: StreamState, now: TimeInterval, device: OpaquePointer) -> SessionEnd? {
        let auto = state.gotFrames && now - state.startedAt >= Self.autoMotorRetryDelay
            && autoMotorRetries < Self.maxAutoMotorRetries
        guard requested || auto else {
            return nil
        }
        if !requested {
            autoMotorRetries += 1
        }
        log.notice("reopen for motor, requested \(requested), auto retry \(self.autoMotorRetries)")
        freenect_stop_video(device)
        return .reopen
    }

    func checkWatchdog(_ dev: OpaquePointer, state: StreamState) -> SessionEnd? {
        let now = ProcessInfo.processInfo.systemUptime
        guard policy.isStalled(now: now, startedAt: state.startedAt, lastFrameAt: lastFrameAt) else {
            return nil
        }
        log.notice("watchdog: no frames, got frames before \(state.gotFrames)")
        freenect_stop_video(dev)
        return state.gotFrames ? .lost : .failed
    }

    func startVideo(_ dev: OpaquePointer, mode: KinectVideoMode) -> Bool {
        let format = mode == .color ? FREENECT_VIDEO_RGB : FREENECT_VIDEO_IR_8BIT
        let frameMode = freenect_find_video_mode(FREENECT_RESOLUTION_MEDIUM, format)
        guard frameMode.is_valid != 0, freenect_set_video_mode(dev, frameMode) >= 0 else {
            return false
        }
        lastFrameAt = nil
        reportedRunning = false
        return freenect_start_video(dev) >= 0
    }

    func handleVideo(dev: OpaquePointer, data: UnsafeMutableRawPointer) {
        let mode = freenect_get_current_video_mode(dev)
        let width = Int(mode.width), height = Int(mode.height)
        guard width == 640, let buffer = pool.make() else {
            return
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            if mode.video_format == FREENECT_VIDEO_IR_8BIT {
                PixelConvert.gray8ToBGRA(source: data, width: width, rows: min(height, 480),
                                         destination: base, destinationBytesPerRow: rowBytes)
            } else {
                PixelConvert.rgb24ToBGRA(source: data, width: width, height: min(height, 480),
                                         destination: base, destinationBytesPerRow: rowBytes)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        lastFrameAt = ProcessInfo.processInfo.systemUptime
        if !reportedRunning {
            reportedRunning = true
            emit(.running)
        }
        let handler = lock.withLock { self.handler }
        handler?.frame(VideoFrame(pixelBuffer: buffer))
    }
}
