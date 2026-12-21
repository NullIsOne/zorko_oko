import CLibFreenect
import Foundation
import os
import ZorkoCore

private let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "kinect")

/// Части Kinect, которые нужны клиенту.
public struct KinectSubdevices: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Камеры: цвет, ИК, глубина.
    public static let camera = KinectSubdevices(rawValue: 1 << 0)
    /// Массив микрофонов (и на 1473 — мотор со светодиодом, они живут в аудиочасти).
    public static let audio = KinectSubdevices(rawValue: 1 << 1)
}

/// Открытое устройство: что из частей реально захватилось.
public struct KinectOpenedDevice: @unchecked Sendable {
    public let device: OpaquePointer
    public let hasCamera: Bool
    public let hasAudio: Bool
    /// Мотор и светодиод.
    public let hasMotor: Bool
}

/// Как закончилась сессия устройства.
public enum KinectSessionEnd: Sendable, Equatable {
    case stopped
    /// Не удалось запустить или данные так и не пошли.
    case failed
    /// Kinect не найден на USB.
    case noDevice
    /// Работал и оборвался (сторож, обрыв USB): пробуем сразу заново.
    case lost
    /// Переоткрытие по просьбе (мотор, новая часть устройства), не считается неудачей.
    case reopen
}

/// Клиент одного открытого Kinect: видео (`KinectSource` в ZorkoInputKinect) или звук (`KinectAudioSource`
/// в ZvonkoInputKinect). Все вызовы — на потоке Kinect, кроме `subdevices`.
public protocol KinectClient: AnyObject, Sendable {
    /// Какие части нужны (с любого потока).
    var subdevices: KinectSubdevices { get }
    /// Устройство открыто: запустить свои потоки. Вернуть конец сессии, если не вышло.
    func kinectOpened(_ device: KinectOpenedDevice, connection: KinectConnection) -> KinectSessionEnd?
    /// Каждый проход цикла событий (~10 раз в секунду и чаще): запросы, сторожа. Конец сессии — если нужен.
    func kinectTick(_ device: KinectOpenedDevice, connection: KinectConnection, now: TimeInterval) -> KinectSessionEnd?
    /// Перед закрытием устройства (или когда клиент отключился): остановить свои потоки.
    func kinectClosing(_ device: KinectOpenedDevice)
    /// Состояние соединения: запуск, ожидание устройства, остановлено.
    func kinectStateChanged(_ state: CaptureState)
    /// Данные от устройства (по умолчанию — пропустить).
    func kinectVideo(_ device: OpaquePointer, data: UnsafeMutableRawPointer)
    func kinectDepth(_ device: OpaquePointer, data: UnsafeMutableRawPointer)
    func kinectAudio(_ device: OpaquePointer, frames: Int, mics: [UnsafeMutablePointer<Int32>])
}

public extension KinectClient {
    func kinectVideo(_: OpaquePointer, data _: UnsafeMutableRawPointer) {}
    func kinectDepth(_: OpaquePointer, data _: UnsafeMutableRawPointer) {}
    func kinectAudio(_: OpaquePointer, frames _: Int, mics _: [UnsafeMutablePointer<Int32>]) {}
}

/// Одно открытое устройство Kinect через libfreenect для всех: камеры, микрофонов, мотора и светодиода.
/// Видео и звук подключаются клиентами (`attach`), устройство открыто, пока есть хоть один клиент.
///
/// Все вызовы libfreenect идут с одного собственного потока: библиотека не потокобезопасна.
/// Уроки этапов 0.0–0.2:
/// - на 1473 мотор и светодиод живут в аудиочасти: открываем `CAMERA | MOTOR` (и `AUDIO`, если нужен звук);
///   если не открылось — только камеру, мотор недоступен, его можно попробовать снова через `retryMotor()`;
/// - запуск с повторами (`RetryPolicy`), после обрыва USB ждём устройство;
/// - новый запуск ждёт, пока прежний полностью закроет устройство (иначе аудиочасть с мотором
///   может не захватиться при быстром переключении Kinect → вебка → Kinect);
/// - если мотор или звук не захватились, Kinect сам переоткрывается ещё до двух раз;
/// - Chrome держит обе части Kinect: захват удаётся, но с повторами.
public final class KinectConnection: @unchecked Sendable {
    public static let tiltRange: ClosedRange<Double> = -27 ... 27

    private let policy: RetryPolicy
    private let lock = NSLock()
    private let wakeup = NSCondition()
    /// Держит поток Kinect всё время его работы: следующий запуск ждёт полного закрытия прежнего.
    private let sessionLock = NSLock()

    // Под `lock`.
    private var clients: [ObjectIdentifier: any KinectClient] = [:]
    /// Отключённые клиенты, которым поток Kinect ещё должен сказать `kinectClosing`.
    private var detached: [any KinectClient] = []
    private var thread: Thread?
    private var stopRequested = false
    /// Номер запуска: поток прежнего запуска, увидев чужой номер, завершается.
    private var generation = 0
    private var pendingTilt: Double?
    private var recording = false
    private var motorRetryRequested = false
    private var lockedOnMotorAvailability: (@Sendable (Bool) -> Void)?

    // Только на потоке Kinect.
    private var sessionClients: [ObjectIdentifier: any KinectClient] = [:]
    private var autoReopens = 0
    private var indicatorDriver = KinectIndicatorDriver()
    private var sessionStartedAt: TimeInterval = 0
    private var lastDataAt: TimeInterval?

    public init(policy: RetryPolicy = .kinect) {
        self.policy = policy
    }

    deinit {
        lock.withLock {
            stopRequested = true
            thread = nil
        }
        wakeup.broadcast()
    }

    /// Доступен ли мотор (и светодиод). Вызывается на потоке Kinect.
    public var onMotorAvailability: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { lockedOnMotorAvailability } }
        set { lock.withLock { lockedOnMotorAvailability = newValue } }
    }

    // MARK: - Клиенты

    /// Подключить клиента; если устройство ещё не открыто — открыть. Если клиенту нужна часть, которой
    /// в открытом устройстве нет (звук при открытой только камере), Kinect переоткроется.
    public func attach(_ client: any KinectClient) {
        lock.lock()
        defer { lock.unlock() }
        clients[ObjectIdentifier(client)] = client
        detached.removeAll { $0 === client }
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

    /// Отключить клиента. Последний клиент закрывает устройство.
    public func detach(_ client: any KinectClient) {
        lock.withLock {
            guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else {
                return
            }
            detached.append(client)
            if clients.isEmpty {
                log.notice("stop, generation \(self.generation)")
                stopRequested = true
                thread = nil
            }
        }
        wakeup.broadcast()
    }

    /// Дождаться, пока устройство закроется (при выходе из приложения: вернуть светодиод в зелёный).
    public func waitUntilClosed(timeout: TimeInterval) {
        if sessionLock.lock(before: Date(timeIntervalSinceNow: timeout)) {
            sessionLock.unlock()
        }
    }

    // MARK: - Мотор и светодиод (с любого потока)

    public func setTilt(degrees: Double) {
        let clamped = min(max(degrees, Self.tiltRange.lowerBound), Self.tiltRange.upperBound)
        lock.withLock { pendingTilt = clamped }
    }

    /// Индикатор записи на светодиоде: мигает красным, пока камеру или микрофон читает звонок.
    public func setRecordingIndicator(_ recording: Bool) {
        lock.withLock {
            guard self.recording != recording else {
                return
            }
            log.notice("indicator \(recording ? "recording" : "idle", privacy: .public)")
            self.recording = recording
        }
    }

    /// Переоткрыть Kinect вместе с мотором (если в прошлый раз мотор не захватился).
    public func retryMotor() {
        lock.withLock { motorRetryRequested = true }
    }

    // MARK: - Для клиентов (поток Kinect)

    /// Клиент получил данные: сессия «работала» (обрыв после этого — `.lost`, а не `.failed`).
    public func markData(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastDataAt = now
    }

    public var retryPolicy: RetryPolicy { policy }
}

// MARK: - Private

private extension KinectConnection {
    static let maxAutoReopens = 2
    /// Сколько ждать после открытия, прежде чем переоткрыть Kinect ради мотора или звука.
    static let autoReopenDelay: TimeInterval = 3

    /// Поток Kinect хранит номер своего запуска в threadDictionary.
    var isStopping: Bool {
        let mine = Thread.current.threadDictionary["zorko.kinect.generation"] as? Int
        return lock.withLock { stopRequested || mine != generation }
    }

    var currentClients: [any KinectClient] { lock.withLock { Array(clients.values) } }

    var wantedSubdevices: KinectSubdevices {
        currentClients.reduce(into: KinectSubdevices()) { $0.formUnion($1.subdevices) }
    }

    func emit(_ state: CaptureState) {
        currentClients.forEach { $0.kinectStateChanged(state) }
    }

    /// Пауза, которую прерывает `detach` последнего клиента.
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

    func run(generation: Int) {
        Thread.current.threadDictionary["zorko.kinect.generation"] = generation
        if !sessionLock.try() {
            log.notice("generation \(generation): waiting for the previous session to close")
            sessionLock.lock()
        }
        defer { sessionLock.unlock() }
        autoReopens = 0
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
        // Отключённым клиентам — «остановлено»; если уже идёт новый запуск, его состояние не перебиваем.
        let finished = lock.withLock { () -> [any KinectClient] in
            defer { detached.removeAll() }
            return self.generation == generation ? detached + Array(clients.values) : detached
        }
        finished.forEach { $0.kinectStateChanged(.stopped) }
    }

    /// Номер следующей попытки после завершения сессии; nil — остановлены.
    static func nextAttempt(after end: KinectSessionEnd, current: Int) -> Int? {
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

    func session() -> KinectSessionEnd {
        var ctxOut: OpaquePointer?
        guard freenect_init(&ctxOut, nil) >= 0, let ctx = ctxOut else {
            log.error("freenect_init failed")
            return .failed
        }
        defer { freenect_shutdown(ctx) }
        freenect_set_log_level(ctx, FREENECT_LOG_ERROR)

        let requested = wantedSubdevices
        let opened: KinectOpenedDevice
        switch openDevice(ctx, wanted: requested) {
        case .success(let device):
            opened = device
        case .failure(let failure):
            return failure.end
        }
        lock.withLock { motorRetryRequested = false }
        if opened.hasMotor {
            autoReopens = 0
        }
        indicatorDriver = KinectIndicatorDriver()
        sessionStartedAt = ProcessInfo.processInfo.systemUptime
        lastDataAt = nil
        onMotorAvailability?(opened.hasMotor)
        installCallbacks(opened.device)

        let end = stream(ctx: ctx, opened: opened, requested: requested)
        for client in sessionClients.values {
            client.kinectClosing(opened)
        }
        closeDetached(opened)
        sessionClients.removeAll()
        if opened.hasMotor {
            indicatorDriver.reset(device: opened.device)
        }
        freenect_close_device(opened.device)
        log.notice("closed, end \(String(describing: end), privacy: .public)")
        onMotorAvailability?(false)
        return end
    }

    struct OpenFailure: Error {
        let end: KinectSessionEnd
    }

    /// Открывает нужные части вместе с мотором, а если не вышло — только камеру (чаще всего мешает Chrome,
    /// держащий аудиочасть; камера при этом обычно открывается).
    func openDevice(_ ctx: OpaquePointer, wanted: KinectSubdevices) -> Result<KinectOpenedDevice, OpenFailure> {
        let motorFlag = FREENECT_DEVICE_MOTOR.rawValue
        let cameraFlag = FREENECT_DEVICE_CAMERA.rawValue
        let audioFlag = FREENECT_DEVICE_AUDIO.rawValue
        var flags = motorFlag
        if wanted.contains(.camera) {
            flags |= cameraFlag
        }
        if wanted.contains(.audio) {
            flags |= audioFlag
        }
        freenect_select_subdevices(ctx, freenect_device_flags(rawValue: flags))
        guard freenect_num_devices(ctx) > 0 else {
            log.info("Kinect not found")
            return .failure(OpenFailure(end: .noDevice))
        }
        var devOut: OpaquePointer?
        let status = freenect_open_device(ctx, &devOut, 0)
        if status >= 0, let dev = devOut {
            // На 1473 мотор и светодиод работают через аудиочасть: libfreenect возвращает
            // CAMERA | AUDIO без флага MOTOR (проверено: enabled = 6, светодиод переключается).
            let enabled = freenect_enabled_subdevices(ctx).rawValue
            let opened = KinectOpenedDevice(device: dev,
                                            hasCamera: enabled & cameraFlag != 0,
                                            hasAudio: wanted.contains(.audio) && enabled & audioFlag != 0,
                                            hasMotor: enabled & (motorFlag | audioFlag) != 0)
            log.notice("""
            opened flags \(flags), enabled subdevices \(enabled), camera \(opened.hasCamera), \
            audio \(opened.hasAudio), motor \(opened.hasMotor)
            """)
            return .success(opened)
        }
        guard wanted.contains(.camera) else {
            log.error("open \(flags) failed (\(status))")
            return .failure(OpenFailure(end: .failed))
        }
        log.notice("open \(flags) failed (\(status)), retrying camera only")
        devOut = nil
        freenect_select_subdevices(ctx, freenect_device_flags(rawValue: cameraFlag))
        guard freenect_open_device(ctx, &devOut, 0) >= 0, let dev = devOut else {
            log.error("open CAMERA failed")
            return .failure(OpenFailure(end: .failed))
        }
        log.notice("opened CAMERA only, motor and audio unavailable")
        return .success(KinectOpenedDevice(device: dev, hasCamera: true, hasAudio: false, hasMotor: false))
    }

    func installCallbacks(_ dev: OpaquePointer) {
        freenect_set_user(dev, Unmanaged.passUnretained(self).toOpaque())
        freenect_set_video_callback(dev) { dev, data, _ in
            guard let dev, let data, let user = freenect_get_user(dev) else {
                return
            }
            Unmanaged<KinectConnection>.fromOpaque(user).takeUnretainedValue().dispatchVideo(dev, data: data)
        }
        freenect_set_depth_callback(dev) { dev, data, _ in
            guard let dev, let data, let user = freenect_get_user(dev) else {
                return
            }
            Unmanaged<KinectConnection>.fromOpaque(user).takeUnretainedValue().dispatchDepth(dev, data: data)
        }
        freenect_set_audio_in_callback(dev) { dev, count, mic1, mic2, mic3, mic4, _, _ in
            guard let dev, let mic1, let mic2, let mic3, let mic4, let user = freenect_get_user(dev) else {
                return
            }
            Unmanaged<KinectConnection>.fromOpaque(user).takeUnretainedValue()
                .dispatchAudio(dev, frames: Int(count), mics: [mic1, mic2, mic3, mic4])
        }
    }

    func dispatchVideo(_ dev: OpaquePointer, data: UnsafeMutableRawPointer) {
        for client in sessionClients.values where client.subdevices.contains(.camera) {
            client.kinectVideo(dev, data: data)
        }
    }

    func dispatchDepth(_ dev: OpaquePointer, data: UnsafeMutableRawPointer) {
        for client in sessionClients.values where client.subdevices.contains(.camera) {
            client.kinectDepth(dev, data: data)
        }
    }

    func dispatchAudio(_ dev: OpaquePointer, frames: Int, mics: [UnsafeMutablePointer<Int32>]) {
        for client in sessionClients.values where client.subdevices.contains(.audio) {
            client.kinectAudio(dev, frames: frames, mics: mics)
        }
    }

    /// Клиенты, подключившиеся к уже открытому устройству, запускают свои потоки; отключившиеся — гасят.
    /// Нужна часть, которой нет в открытом устройстве, — переоткрыть (один раз на набор частей).
    func syncClients(_ opened: KinectOpenedDevice, requested: KinectSubdevices) -> KinectSessionEnd? {
        closeDetached(opened)
        let current = lock.withLock { clients }
        for (id, client) in current where sessionClients[id] == nil {
            if !requested.isSuperset(of: client.subdevices) {
                log.notice("new client needs \(client.subdevices.rawValue), reopening")
                return .reopen
            }
            sessionClients[id] = client
            if let end = client.kinectOpened(opened, connection: self) {
                return end
            }
        }
        return nil
    }

    func closeDetached(_ opened: KinectOpenedDevice) {
        let gone = lock.withLock { () -> [any KinectClient] in
            let gone = detached.filter { client in sessionClients[ObjectIdentifier(client)] != nil }
            detached.removeAll { client in sessionClients[ObjectIdentifier(client)] != nil }
            return gone
        }
        for client in gone {
            client.kinectClosing(opened)
            sessionClients[ObjectIdentifier(client)] = nil
            client.kinectStateChanged(.stopped)
        }
    }

    func stream(ctx: OpaquePointer, opened: KinectOpenedDevice, requested: KinectSubdevices) -> KinectSessionEnd {
        if let end = syncClients(opened, requested: requested) {
            return end
        }
        while true {
            var timeout = timeval(tv_sec: 0, tv_usec: 100_000)
            if isStopping {
                return .stopped
            }
            if freenect_process_events_timeout(ctx, &timeout) < 0 {
                log.error("process_events error, got data \(self.lastDataAt != nil)")
                return lastDataAt != nil ? .lost : .failed
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let end = syncClients(opened, requested: requested) ?? applyMotor(opened, now: now) {
                return end
            }
            for client in sessionClients.values {
                if let end = client.kinectTick(opened, connection: self, now: now) {
                    return end
                }
            }
        }
    }

    /// Наклон, светодиод и повтор мотора — всё на потоке Kinect.
    func applyMotor(_ opened: KinectOpenedDevice, now: TimeInterval) -> KinectSessionEnd? {
        let (tilt, recording, reopen) = lock.withLock { () -> (Double?, Bool, Bool) in
            defer { pendingTilt = nil }
            return (pendingTilt, self.recording, motorRetryRequested)
        }
        let dev = opened.device
        guard opened.hasMotor else {
            return autoReopen(requested: reopen, now: now)
        }
        if let tilt {
            let result = freenect_set_tilt_degs(dev, tilt)
            log.info("tilt \(tilt) -> \(result)")
        }
        indicatorDriver.set(recording: recording, device: dev, now: now)
        indicatorDriver.tick(device: dev, now: now)
        return nil
    }

    /// Мотор (и звук) не захватился: переоткрыть Kinect по кнопке «Повторить» или сами, пока не исчерпаны попытки.
    func autoReopen(requested: Bool, now: TimeInterval) -> KinectSessionEnd? {
        let auto = lastDataAt != nil && now - sessionStartedAt >= Self.autoReopenDelay
            && autoReopens < Self.maxAutoReopens
        guard requested || auto else {
            return nil
        }
        if !requested {
            autoReopens += 1
        }
        log.notice("reopen for motor, requested \(requested), auto retry \(self.autoReopens)")
        return .reopen
    }
}
