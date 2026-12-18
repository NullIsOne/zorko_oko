@preconcurrency import AVFoundation
import os
import ZorkoCore

/// Любой микрофон macOS (встроенный, гарнитура, вебка) через AUHAL (`HALInputUnit`). Отдаёт Float32 с частотой
/// и каналами устройства (вебка — 1 канал 16 кГц), к 48 кГц приводит конвейер.
///
/// Колбэк устройства на потоке реального времени с его собственным буфером (tap у AVAudioEngine отдаёт куски
/// по ~100 мс), дальше `RealtimeAudioCapture` переносит звук на рабочий поток кусками по ~10 мс.
///
/// Устройство отключили или оно перестало давать звук — `waitingForDevice`; появилось снова — запуск сам.
/// Сбой запуска — повторы по `RetryPolicy`. Наши виртуальные микрофоны не открываются никогда.
public final class SystemMicSource: AudioSource, @unchecked Sendable {
    /// UID выбранного микрофона; nil — системный по умолчанию (кроме наших виртуальных).
    public let deviceUID: String?

    private let devices: SystemAudioDevices
    private let retry: RetryPolicy
    private let queue = DispatchQueue(label: "zvonko.systemmic", qos: .userInitiated)

    private let lock = NSLock()
    // Под `lock`: читается и с потока звука.
    private var lockedHandler: AudioCaptureHandler?
    private var reportedRunning = false
    private var lastChunkAt: TimeInterval?

    // Только на `queue`.
    private var engine: HALInputUnit?
    private var deviceObservation: AnyObject?
    private var active = false
    private var attempt = 0
    private var startedAt: TimeInterval = 0
    private var openedUID: String?

    public init(deviceUID: String?, devices: SystemAudioDevices = SystemAudioDevices(), retry: RetryPolicy = .microphone) {
        self.deviceUID = deviceUID
        self.devices = devices
        self.retry = retry
    }

    public func start(handler: AudioCaptureHandler) {
        queue.async { [self] in
            lock.withLock { lockedHandler = handler }
            guard !active else {
                return
            }
            active = true
            attempt = 0
            observeDevices()
            startEngine()
            scheduleWatchdog()
        }
    }

    public func stop() {
        queue.async { [self] in
            active = false
            deviceObservation = nil
            stopEngine()
            handler?.state(.stopped)
        }
    }
}

public extension RetryPolicy {
    /// Микрофон поднимается быстрее Kinect; без звука 2 с при работающем движке — перезапуск.
    static let microphone = RetryPolicy(quickDelays: [0.5, 1, 2], devicePollInterval: 2, stallTimeout: 2, startupTimeout: 3)
}

// MARK: - Private

private extension SystemMicSource {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")
    static let deniedMessage = "Нет разрешения «Микрофон» для Zorko Oko"

    var handler: AudioCaptureHandler? { lock.withLock { lockedHandler } }

    func observeDevices() {
        // Список устройств поменялся: выбранный микрофон пропал или появился.
        deviceObservation = devices.observeChanges { [weak self] in
            guard let self else {
                return
            }
            queue.async { self.devicesChanged() }
        }
    }

    func devicesChanged() {
        guard active else {
            return
        }
        let target = resolveDevice()
        if engine != nil, target?.id != openedUID {
            // Открытое устройство пропало или сменился микрофон по умолчанию.
            Self.log.notice("device list changed, reopening")
            stopEngine()
            attempt = 0
            startEngine()
        } else if engine == nil, target != nil {
            attempt = 0
            startEngine()
        }
    }

    func resolveDevice() -> AudioDeviceInfo? {
        AudioDeviceFilter.resolve(requested: deviceUID, defaultUID: devices.defaultInputUID(), available: devices.available())
    }

    /// Запуск с проверкой разрешения «Микрофон»: в первый раз macOS спросит пользователя,
    /// при отказе ждём, пока разрешение включат, и запускаемся сами.
    func startEngine() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startAuthorizedEngine()
        case .notDetermined:
            handler?.state(.starting(attempt: 1))
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                guard let self else {
                    return
                }
                queue.async {
                    if self.active, self.engine == nil {
                        self.startEngine()
                    }
                }
            }
        default:
            handler?.state(.failed(Self.deniedMessage))
            retryLater(after: retry.devicePollInterval)
        }
    }

    func startAuthorizedEngine() {
        guard let device = resolveDevice(), let deviceID = SystemAudioDevices.deviceID(forUID: device.id) else {
            handler?.state(.waitingForDevice)
            return
        }
        attempt += 1
        handler?.state(.starting(attempt: attempt))
        let sink = handler
        let engine: HALInputUnit
        do {
            engine = try HALInputUnit(deviceID: deviceID) { channels, rate in
                RealtimeAudioCapture(channelCount: channels, sampleRate: rate, maxChunk: 0.01) { [weak self] chunk in
                    self?.deliver(chunk, to: sink)
                }
            }
            try engine.start()
        } catch {
            Self.log.error("mic start failed: \(error.localizedDescription, privacy: .public)")
            failAttempt(device: device, error: error)
            return
        }
        sink?.format(AudioInputFormat(deviceName: device.name, deviceUID: device.id, channelCount: engine.channelCount,
                                      sampleRate: engine.sampleRate))
        let format = "\(engine.channelCount) ch, \(engine.sampleRate) Hz"
        Self.log.notice("mic \(device.name, privacy: .private): \(format, privacy: .public), attempt \(self.attempt)")
        lock.withLock {
            reportedRunning = false
            lastChunkAt = nil
        }
        startedAt = ProcessInfo.processInfo.systemUptime
        openedUID = device.id
        self.engine = engine
    }

    func failAttempt(device: AudioDeviceInfo, error: Error) {
        if retry.isWaitingForDevice(beforeAttempt: attempt + 1) {
            handler?.state(.failed("Микрофон «\(device.name)» не открылся: \(error.localizedDescription)"))
        }
        retryLater(after: retry.delay(beforeAttempt: attempt + 1))
    }

    func retryLater(after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, active, engine == nil else {
                return
            }
            startEngine()
        }
    }

    func stopEngine() {
        engine?.stop()
        engine = nil
        openedUID = nil
    }

    /// Сторож: движок запущен, а звука нет — перезапуск (устройство могли выдернуть без уведомления).
    func scheduleWatchdog() {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, active else {
                return
            }
            let lastChunk = lock.withLock { lastChunkAt }
            if lastChunk != nil {
                // Звук пошёл: следующий сбой снова начинается с быстрых повторов.
                attempt = 0
            }
            let now = ProcessInfo.processInfo.systemUptime
            if engine != nil, retry.isStalled(now: now, startedAt: startedAt, lastFrameAt: lastChunk) {
                Self.log.notice("mic stalled, restarting")
                stopEngine()
                startEngine()
            }
            scheduleWatchdog()
        }
    }

    /// Рабочий поток захвата: состояние «звук идёт» по первому куску, дальше — конвейеру.
    func deliver(_ chunk: AudioChunk, to sink: AudioCaptureHandler?) {
        guard let sink else {
            return
        }
        let firstChunk = lock.withLock { () -> Bool in
            lastChunkAt = ProcessInfo.processInfo.systemUptime
            defer { reportedRunning = true }
            return !reportedRunning
        }
        if firstChunk {
            sink.state(.running)
        }
        sink.chunk(chunk)
    }
}
