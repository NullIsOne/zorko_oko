import CLibFreenect
import CoreMedia
import Foundation
import os
import ZorkoCore
import ZorkoInput

private let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "kinect")

/// Kinect для Xbox 360 через libfreenect: видеопоток (цвет 640×480 или ИК 640×488 → 640×480),
/// по запросу поток глубины, плюс мотор наклона и светодиод.
///
/// Глубина (этап 0.2) идёт параллельно с видео и кладётся в `VideoFrame.depth`. С цветом — режим
/// `FREENECT_DEPTH_REGISTERED` (миллиметры, совмещённые с цветом 640×480), с ИК — `FREENECT_DEPTH_MM`:
/// он снят той же ИК-камерой, поэтому совпадает с ИК-картинкой с точностью до сдвига `infraredDepthOffset`.
/// Поток глубины включается, только когда он нужен эффектам; если он встал, перезапускается сам.
///
/// Все вызовы libfreenect идут с одного собственного потока: библиотека не потокобезопасна.
/// Уроки этапа 0.0:
/// - открываем `CAMERA | MOTOR` (на 1473 мотор находится через камеру); если не открылось — только камеру,
///   мотор недоступен, его можно попробовать снова через `retryMotor()`;
/// - запуск с повторами, сторож «нет кадров 2 с» перезапускает поток, после обрыва USB ждём устройство;
/// - новый запуск ждёт, пока прежний полностью закроет устройство (иначе аудиочасть с мотором
///   может не захватиться при быстром переключении Kinect → вебка → Kinect);
/// - если мотор не захватился, Kinect сам переоткрывается ещё до двух раз;
/// - светодиод — индикатор записи (`IndicatorState`, `KinectIndicatorDriver`), при закрытии возвращается в зелёный.
public final class KinectSource: KinectDevice, @unchecked Sendable {
    public static let tiltRange: ClosedRange<Double> = -27 ... 27
    /// Яркость ИК-проектора 1473 (`freenect_set_ir_brightness`).
    public static let irBrightnessRange: ClosedRange<Int> = 1 ... 50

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
    private var desiredMode: VideoMode
    private var pendingTilt: Double?
    private var indicator: IndicatorState = .idle
    private var motorRetryRequested = false
    private var desiredDepth = false
    private var desiredIRBrightness: Int?
    private var pendingColorSample: (@Sendable (Double?) -> Void)?

    // Только на потоке Kinect.
    private var lastFrameAt: TimeInterval?
    private var reportedRunning = false
    private var autoMotorRetries = 0
    private var indicatorDriver = KinectIndicatorDriver()
    private let pool = PixelBufferPool(width: 640, height: 480)
    private var latestDepth: DepthFrame?
    /// Идёт замер яркости цветом (поток Kinect).
    private var colorSample: ColorSample?
    private var lastDepthAt: TimeInterval?

    /// Доступен ли мотор (и светодиод). Вызывается на потоке Kinect.
    public var onMotorAvailability: (@Sendable (Bool) -> Void)?

    public init(mode: VideoMode = .color, policy: RetryPolicy = .kinect) {
        self.desiredMode = mode
        self.policy = policy
    }

    deinit {
        stop()
    }

    // MARK: - Управление (с любого потока)

    public var tiltRange: ClosedRange<Double> { Self.tiltRange }

    public var irBrightnessRange: ClosedRange<Int> { Self.irBrightnessRange }

    public var irBrightness: Int? {
        get { lock.withLock { desiredIRBrightness } }
        set {
            let range = Self.irBrightnessRange
            lock.withLock { desiredIRBrightness = newValue.map { min(max($0, range.lowerBound), range.upperBound) } }
        }
    }

    public func sampleColorBrightness(completion: @escaping @Sendable (Double?) -> Void) {
        lock.withLock {
            // Новый запрос заменяет прежний, который ещё не начался.
            pendingColorSample?(nil)
            pendingColorSample = completion
        }
    }

    public var depthEnabled: Bool {
        get { lock.withLock { desiredDepth } }
        set { lock.withLock { desiredDepth = newValue } }
    }

    public var mode: VideoMode {
        get { lock.withLock { desiredMode } }
        set { lock.withLock { desiredMode = newValue } }
    }

    public func setTilt(degrees: Double) {
        let clamped = min(max(degrees, Self.tiltRange.lowerBound), Self.tiltRange.upperBound)
        lock.withLock { pendingTilt = clamped }
    }

    /// Индикатор записи на светодиоде; применяется, пока мотор (и светодиод) доступен.
    public func setIndicator(_ indicator: IndicatorState) {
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
        if let sample = colorSample {
            // Сессия закончилась посреди замера: сообщить, что замера не будет.
            colorSample = nil
            sample.completion(nil)
        }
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
        var mode: VideoMode
        var startedAt = ProcessInfo.processInfo.systemUptime
        var gotFrames = false
        var depthOn = false
        var depthStartedAt: TimeInterval = 0
        /// Перезапуски вставшей глубины подряд; после `maxDepthRestarts` переоткрываем Kinect целиком.
        var depthRestarts = 0
        /// Яркость проектора, выставленная в этой сессии (nil — не трогали).
        var irBrightness: Int?
    }

    static let maxDepthRestarts = 3
    /// Глубина старше этого к видеокадру не прикладывается.
    static let depthMaxAge: TimeInterval = 0.1
    /// Сдвиг глубины (`FREENECT_DEPTH_MM`) относительно ИК-картинки 640×480 в пикселях.
    /// ИК 640×488 обрезается до 480 строк сверху, глубина снята той же камерой.
    static let infraredDepthOffset = (x: 0, y: 0)

    func stream(ctx: OpaquePointer, opened: OpenedDevice) -> SessionEnd {
        let dev = opened.device
        freenect_set_user(dev, Unmanaged.passUnretained(self).toOpaque())
        freenect_set_video_callback(dev) { dev, data, _ in
            guard let dev, let data, let user = freenect_get_user(dev) else {
                return
            }
            Unmanaged<KinectSource>.fromOpaque(user).takeUnretainedValue().handleVideo(dev: dev, data: data)
        }
        freenect_set_depth_callback(dev) { dev, data, _ in
            guard let dev, let data, let user = freenect_get_user(dev) else {
                return
            }
            Unmanaged<KinectSource>.fromOpaque(user).takeUnretainedValue().handleDepth(dev: dev, data: data)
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
                stopStreams(dev, state: &state)
                return .stopped
            }
            if freenect_process_events_timeout(ctx, &timeout) < 0 {
                log.error("process_events error, got frames \(state.gotFrames)")
                return state.gotFrames ? .lost : .failed
            }
            if lastFrameAt != nil {
                state.gotFrames = true
            }
            if let end = applyRequests(opened: opened, state: &state)
                ?? checkWatchdog(dev, state: &state)
                ?? checkDepthWatchdog(dev, state: &state) {
                return end
            }
        }
    }

    /// Смена режима, наклон, светодиод и повтор мотора — всё на потоке Kinect.
    func applyRequests(opened: OpenedDevice, state: inout StreamState) -> SessionEnd? {
        let dev = opened.device
        let now = ProcessInfo.processInfo.systemUptime
        let (wantedMode, tilt, indicator, reopen, wantedDepth) = lock.withLock {
            () -> (VideoMode, Double?, IndicatorState, Bool, Bool) in
            defer { pendingTilt = nil }
            return (desiredMode, pendingTilt, self.indicator, motorRetryRequested, desiredDepth)
        }
        applyIRBrightness(dev, state: &state)
        if let end = applyColorSample(dev, state: &state, now: now) {
            return end
        }
        if colorSample != nil {
            // Пока идёт замер, режим и глубину не трогаем: вернёмся в ИК и применим запросы потом.
            return nil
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
            if state.depthOn {
                // Режим глубины зависит от видео: совмещённая с цветом или с ИК-камерой.
                stopDepth(dev, state: &state)
                startDepth(dev, state: &state, now: now)
            }
        }
        if wantedDepth != state.depthOn {
            if wantedDepth {
                startDepth(dev, state: &state, now: now)
            } else {
                stopDepth(dev, state: &state)
            }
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
        var stopped = state
        stopStreams(device, state: &stopped)
        return .reopen
    }

    func checkWatchdog(_ dev: OpaquePointer, state: inout StreamState) -> SessionEnd? {
        let now = ProcessInfo.processInfo.systemUptime
        guard policy.isStalled(now: now, startedAt: state.startedAt, lastFrameAt: lastFrameAt) else {
            return nil
        }
        let gotFrames = state.gotFrames
        log.notice("watchdog: no frames, got frames before \(gotFrames)")
        stopStreams(dev, state: &state)
        return state.gotFrames ? .lost : .failed
    }

    /// Глубина встала при живом видео: перезапускаем только её, а после нескольких неудач подряд —
    /// весь Kinect (как сторож видео из 0.1).
    func checkDepthWatchdog(_ dev: OpaquePointer, state: inout StreamState) -> SessionEnd? {
        let now = ProcessInfo.processInfo.systemUptime
        guard state.depthOn,
              policy.isStalled(now: now, startedAt: state.depthStartedAt, lastFrameAt: lastDepthAt)
        else {
            return nil
        }
        state.depthRestarts += 1
        let restarts = state.depthRestarts
        log.notice("depth watchdog: no depth frames, restart \(restarts)")
        guard state.depthRestarts <= Self.maxDepthRestarts else {
            stopStreams(dev, state: &state)
            return state.gotFrames ? .lost : .failed
        }
        stopDepth(dev, state: &state)
        startDepth(dev, state: &state, now: now)
        state.depthRestarts = restarts
        return nil
    }

    /// Яркость проектора меняется на лету, по камере (мотор не нужен).
    func applyIRBrightness(_ dev: OpaquePointer, state: inout StreamState) {
        let wanted = lock.withLock { desiredIRBrightness }
        guard let wanted, wanted != state.irBrightness else {
            return
        }
        let result = freenect_set_ir_brightness(dev, UInt16(wanted))
        log.notice("ir brightness \(wanted) -> \(result), now \(freenect_get_ir_brightness(dev))")
        state.irBrightness = wanted
    }

    func stopStreams(_ dev: OpaquePointer, state: inout StreamState) {
        stopDepth(dev, state: &state)
        freenect_stop_video(dev)
    }

    func startDepth(_ dev: OpaquePointer, state: inout StreamState, now: TimeInterval) {
        let mode = state.mode
        let format = mode == .color ? FREENECT_DEPTH_REGISTERED : FREENECT_DEPTH_MM
        let frameMode = freenect_find_depth_mode(FREENECT_RESOLUTION_MEDIUM, format)
        latestDepth = nil
        lastDepthAt = nil
        state.depthStartedAt = now
        state.depthRestarts = 0
        guard frameMode.is_valid != 0, freenect_set_depth_mode(dev, frameMode) >= 0,
              freenect_start_depth(dev) >= 0
        else {
            // Сторож глубины повторит запуск.
            log.error("start depth failed, mode \(mode.rawValue, privacy: .public)")
            state.depthOn = true
            return
        }
        log.notice("depth started, \(mode == .color ? "registered" : "mm", privacy: .public)")
        state.depthOn = true
    }

    func stopDepth(_ dev: OpaquePointer, state: inout StreamState) {
        guard state.depthOn else {
            return
        }
        freenect_stop_depth(dev)
        state.depthOn = false
        latestDepth = nil
        lastDepthAt = nil
        log.notice("depth stopped")
    }

    func handleDepth(dev: OpaquePointer, data: UnsafeMutableRawPointer) {
        let mode = freenect_get_current_depth_mode(dev)
        let width = Int(mode.width), height = Int(mode.height)
        guard width > 0, height > 0 else {
            return
        }
        let count = width * height
        // Копия одним memcpy: в отладочной сборке создание массива из последовательности идёт поэлементно.
        var millimeters = [UInt16](unsafeUninitializedCapacity: count) { buffer, initialized in
            buffer.baseAddress?.update(from: data.assumingMemoryBound(to: UInt16.self), count: count)
            initialized = count
        }
        if mode.depth_format == FREENECT_DEPTH_MM {
            millimeters = Self.shifted(millimeters, width: width, height: height,
                                       dx: Self.infraredDepthOffset.x, dy: Self.infraredDepthOffset.y)
        }
        latestDepth = DepthFrame(width: width, height: height, millimeters: millimeters)
        lastDepthAt = ProcessInfo.processInfo.systemUptime
    }

    /// Замер яркости цветом в ИК-режиме: переключиться в цвет, дождаться, пока цветная камера подстроит
    /// экспозицию (`colorSampleSkipFrames`), усреднить несколько кадров и вернуться в ИК.
    func applyColorSample(_ dev: OpaquePointer, state: inout StreamState, now: TimeInterval) -> SessionEnd? {
        if var sample = colorSample {
            let timedOut = now - sample.startedAt > Self.colorSampleTimeout
            guard sample.isComplete || timedOut else {
                return nil
            }
            let brightness = sample.isComplete ? sample.average : nil
            colorSample = nil
            sample.frames = 0
            log.notice("color sample \(brightness.map { String(format: "%.2f", $0) } ?? "failed", privacy: .public), back to IR")
            sample.completion(brightness)
            freenect_stop_video(dev)
            guard switchVideo(dev, to: .infrared) else {
                return .failed
            }
            state.startedAt = now
            return nil
        }
        let request = lock.withLock { () -> (@Sendable (Double?) -> Void)? in
            defer { pendingColorSample = nil }
            return pendingColorSample
        }
        guard let request else {
            return nil
        }
        guard state.mode == .infrared else {
            request(nil)
            return nil
        }
        log.notice("color sample: switching to color briefly")
        freenect_stop_video(dev)
        guard switchVideo(dev, to: .color) else {
            request(nil)
            return .failed
        }
        state.startedAt = now
        colorSample = ColorSample(completion: request, startedAt: now)
        return nil
    }

    /// Смена формата видео без сброса «кадры идут»: замер яркости не должен выглядеть как перезапуск.
    func switchVideo(_ dev: OpaquePointer, to mode: VideoMode) -> Bool {
        let format = mode == .color ? FREENECT_VIDEO_RGB : FREENECT_VIDEO_IR_8BIT
        let frameMode = freenect_find_video_mode(FREENECT_RESOLUTION_MEDIUM, format)
        guard frameMode.is_valid != 0, freenect_set_video_mode(dev, frameMode) >= 0 else {
            return false
        }
        lastFrameAt = nil
        return freenect_start_video(dev) >= 0
    }

    func startVideo(_ dev: OpaquePointer, mode: VideoMode) -> Bool {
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
        if colorSample != nil {
            // Кадры замера в выход не идут: в звонке на долю секунды замирает последний ИК-кадр.
            if mode.video_format == FREENECT_VIDEO_RGB {
                colorSample?.add(Self.averageLuma(rgb: data, width: width, height: min(height, 480)))
            }
            return
        }
        if !reportedRunning {
            reportedRunning = true
            emit(.running)
        }
        let handler = lock.withLock { self.handler }
        handler?.frame(VideoFrame(pixelBuffer: buffer, depth: freshDepth(now: lastFrameAt ?? 0)))
    }

    func freshDepth(now: TimeInterval) -> DepthFrame? {
        guard let lastDepthAt, now - lastDepthAt <= Self.depthMaxAge else {
            return nil
        }
        return latestDepth
    }
}

// MARK: - Глубина

extension KinectSource {
    /// Сдвигает карту глубины на `dx`, `dy` пикселей; открывшийся край — без данных (0).
    static func shifted(_ millimeters: [UInt16], width: Int, height: Int, dx: Int, dy: Int) -> [UInt16] {
        guard dx != 0 || dy != 0 else {
            return millimeters
        }
        var result = [UInt16](repeating: DepthFrame.noValue, count: millimeters.count)
        for y in 0 ..< height {
            let sourceY = y - dy
            guard sourceY >= 0, sourceY < height else {
                continue
            }
            for x in 0 ..< width {
                let sourceX = x - dx
                guard sourceX >= 0, sourceX < width else {
                    continue
                }
                result[y * width + x] = millimeters[sourceY * width + sourceX]
            }
        }
        return result
    }
}

// MARK: - Замер яркости цветом

extension KinectSource {
    /// Первые кадры после переключения цветная камера подстраивает экспозицию — их пропускаем.
    static let colorSampleSkipFrames = 6
    /// Сколько кадров усредняем после пропуска.
    static let colorSampleFrames = 4
    /// Нет цветных кадров столько секунд — замер не удался, возвращаемся в ИК.
    static let colorSampleTimeout: TimeInterval = 2

    struct ColorSample {
        let completion: @Sendable (Double?) -> Void
        let startedAt: TimeInterval
        var frames = 0
        var sum = 0.0
        var counted = 0

        var isComplete: Bool { counted >= KinectSource.colorSampleFrames }
        var average: Double { counted == 0 ? 0 : sum / Double(counted) }

        mutating func add(_ brightness: Double) {
            frames += 1
            guard frames > KinectSource.colorSampleSkipFrames, !isComplete else {
                return
            }
            sum += brightness
            counted += 1
        }
    }

    /// Средняя яркость RGB24-кадра 0…1 по сетке через `step` пикселей (около 5 тысяч точек на 640×480).
    static func averageLuma(rgb: UnsafeRawPointer, width: Int, height: Int, step: Int = 8) -> Double {
        let pixels = rgb.assumingMemoryBound(to: UInt8.self)
        var sum = 0, count = 0
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let index = (y * width + x) * 3
                // Яркость по Rec. 601 в целых: (77 R + 150 G + 29 B) / 256.
                sum += (77 * Int(pixels[index]) + 150 * Int(pixels[index + 1]) + 29 * Int(pixels[index + 2])) >> 8
                count += 1
            }
        }
        return count == 0 ? 0 : Double(sum) / Double(count) / 255
    }
}
