import Foundation
import ZorkoCore
import ZvonkoInput

/// Источник звука для тестов: запоминает вызовы и отдаёт звук, формат и состояния по команде.
public final class FakeAudioSource: AudioSource, @unchecked Sendable {
    public enum Call: Equatable {
        case start
        case stop
    }

    /// Какой микрофон просили открыть (nil — по умолчанию); для Kinect — «kinect».
    public let label: String?

    private let lock = NSLock()
    private var lockedCalls: [Call] = []
    private var lockedHandler: AudioCaptureHandler?

    public init(label: String?) {
        self.label = label
    }

    public var calls: [Call] { lock.withLock { lockedCalls } }
    public var isStarted: Bool { lock.withLock { lockedCalls.last == .start } }

    public func start(handler: AudioCaptureHandler) {
        lock.withLock {
            lockedHandler = handler
            lockedCalls.append(.start)
        }
    }

    public func stop() {
        lock.withLock { lockedCalls.append(.stop) }
    }

    /// Состояние так, как его прислал бы источник со своего потока.
    public func emit(_ state: CaptureState) {
        let handler = lock.withLock { lockedHandler }
        handler?.state(state)
    }

    public func emit(_ chunk: AudioChunk) {
        let handler = lock.withLock { lockedHandler }
        handler?.chunk(chunk)
    }

    public func emit(_ format: AudioInputFormat) {
        let handler = lock.withLock { lockedHandler }
        handler?.format(format)
    }
}

/// Список микрофонов для тестов: меняется командой, подписчики узнают об этом как от Core Audio.
public final class FakeAudioDevices: AudioDeviceProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var lockedDevices: [AudioDeviceInfo]
    private var lockedDefault: String?
    private var observers: [@MainActor @Sendable () -> Void] = []

    public init(_ devices: [AudioDeviceInfo] = [], defaultUID: String? = nil) {
        lockedDevices = devices
        lockedDefault = defaultUID
    }

    public func available() -> [AudioDeviceInfo] {
        AudioDeviceFilter.usable(lock.withLock { lockedDevices })
    }

    public func defaultInputUID() -> String? { lock.withLock { lockedDefault } }

    public func observeChanges(_ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject {
        lock.withLock { observers.append(onChange) }
        return NSObject()
    }

    /// Подключили или отключили устройства.
    @MainActor
    public func set(_ devices: [AudioDeviceInfo]) {
        let observers = lock.withLock {
            lockedDevices = devices
            return self.observers
        }
        observers.forEach { $0() }
    }
}

/// Свой UserDefaults на каждый тест, чтобы тесты не трогали настройки приложения и друг друга.
public func makeAudioTestDefaults() -> UserDefaults {
    let name = "zvonko.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name) ?? .standard
    defaults.removePersistentDomain(forName: name)
    return defaults
}

/// Ждёт, пока условие станет истинным (колбэки источников переходят на главный поток через `Task`).
/// Запас 10 с — на загруженный раннер CI; сбывшееся условие возвращается сразу, тест не замедляется.
@MainActor
public func eventuallyAudio(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        guard Date() < deadline else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// Вывод звука для тестов: копит записанное, подключается по команде.
public final class FakeAudioSink: AudioSink, @unchecked Sendable {
    public let deviceName: String

    private let lock = NSLock()
    private var lockedSamples: [Float] = []
    private var lockedConnected = false
    private var lockedCanConnect: Bool
    private var lockedListened: Bool?
    private var lockedDisconnects = 0
    private var lockedPulling = true
    private var lockedDelivered = 0

    public init(deviceName: String = "Fake Microphone", canConnect: Bool = true) {
        self.deviceName = deviceName
        lockedCanConnect = canConnect
    }

    public var samples: [Float] { lock.withLock { lockedSamples } }
    public var disconnects: Int { lock.withLock { lockedDisconnects } }
    public var isConnected: Bool { lock.withLock { lockedConnected } }

    public var canConnect: Bool {
        get { lock.withLock { lockedCanConnect } }
        set { lock.withLock { lockedCanConnect = newValue } }
    }

    public var isListened: Bool? {
        get { lock.withLock { lockedListened } }
        set { lock.withLock { lockedListened = newValue } }
    }

    /// Устройство живо и забирает кадры (как колбэк AUHAL); false — «умерло» после перезапуска coreaudiod.
    public var pulling: Bool {
        get { lock.withLock { lockedPulling } }
        set { lock.withLock { lockedPulling = newValue } }
    }

    /// Каждый опрос живого подключённого устройства — ещё 10 мс забранных кадров; пик — по последним записанным.
    public var stats: AudioSinkStats {
        lock.withLock {
            if lockedConnected, lockedPulling {
                lockedDelivered += 480
            }
            let peak = lockedSamples.suffix(4800).map(abs).max() ?? 0
            return AudioSinkStats(bufferedMs: 15, deliveredFrames: lockedDelivered, deliveredPeak: peak)
        }
    }

    @discardableResult
    public func connectIfNeeded() -> Bool {
        lock.withLock {
            if lockedCanConnect {
                lockedConnected = true
            }
            return lockedConnected
        }
    }

    public func write(_ samples: UnsafeBufferPointer<Float>) {
        lock.withLock { lockedSamples += samples }
    }

    /// 0,1 с тона 440 Гц, как будто конвейер прислал звук.
    public func writeTone() {
        let tone = (0 ..< 4800).map { Float(0.3 * sin(2 * Double.pi * 440 * Double($0) / 48000)) }
        tone.withUnsafeBufferPointer { write($0) }
    }

    public func disconnect() {
        lock.withLock {
            lockedConnected = false
            lockedDisconnects += 1
        }
    }
}

/// Системная громкость входа для тестов: значение по UID, изменения «из другого приложения» по команде.
public final class FakeInputVolume: InputVolumeProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var volumes: [String: Float]
    private var settable: Bool
    private var observers: [String: [@MainActor @Sendable () -> Void]] = [:]
    private var lockedSets: [Float] = []

    public init(_ volumes: [String: Float] = [:], settable: Bool = true) {
        self.volumes = volumes
        self.settable = settable
    }

    /// Сколько раз громкость меняли через провайдер (наше приложение).
    public var sets: [Float] { lock.withLock { lockedSets } }

    public func inputVolume(deviceUID: String) -> Float? { lock.withLock { volumes[deviceUID] } }
    public func canSetInputVolume(deviceUID: String) -> Bool { lock.withLock { settable && volumes[deviceUID] != nil } }

    public func setInputVolume(_ volume: Float, deviceUID: String) {
        lock.withLock {
            volumes[deviceUID] = volume
            lockedSets.append(volume)
        }
    }

    public func observeInputVolume(deviceUID: String, _ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject? {
        lock.withLock { observers[deviceUID, default: []].append(onChange) }
        return NSObject()
    }

    /// Громкость поменяло другое приложение (Zoom).
    @MainActor
    public func externalChange(_ volume: Float, deviceUID: String) {
        let callbacks = lock.withLock {
            volumes[deviceUID] = volume
            return observers[deviceUID] ?? []
        }
        callbacks.forEach { $0() }
    }
}

/// Опора эхоподавления для тестов: звук «из динамиков» по команде.
public final class FakeEchoReference: EchoReferenceSource, @unchecked Sendable {
    private let lock = NSLock()
    private var onChunk: (@Sendable (AudioChunk) -> Void)?
    private var lockedStarts = 0
    private var lockedStops = 0
    public var failure: Error?

    public init() {}

    public var starts: Int { lock.withLock { lockedStarts } }
    public var stops: Int { lock.withLock { lockedStops } }
    public var isRunning: Bool { lock.withLock { onChunk != nil } }

    public func start(onChunk: @escaping @Sendable (AudioChunk) -> Void) throws {
        if let failure {
            throw failure
        }
        lock.withLock {
            self.onChunk = onChunk
            lockedStarts += 1
        }
    }

    public func stop() {
        lock.withLock {
            onChunk = nil
            lockedStops += 1
        }
    }

    public func emit(_ chunk: AudioChunk) {
        let callback = lock.withLock { onChunk }
        callback?(chunk)
    }
}
