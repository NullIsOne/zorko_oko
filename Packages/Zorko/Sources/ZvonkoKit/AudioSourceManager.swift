import Foundation
import Observation
import os
import ZorkoCore
import ZvonkoInput

/// Куда AudioSourceManager отдаёт звук. В приложении это `AudioProcessor`, в тестах — фейк.
/// `push` вызывается на потоке источника.
public protocol AudioSourceOutput: AnyObject, Sendable {
    func push(_ chunk: AudioChunk)
    /// Источник сменился: громкость считается заново.
    func sourceChanged()
}

/// Что реально открыто после разбора выбора «как камера» и «по умолчанию».
public enum ResolvedAudioSource: Hashable, Sendable {
    case kinect
    /// Микрофон macOS; nil — системный по умолчанию.
    case system(deviceID: String?)
}

/// Выбор источника звука и его жизненный цикл, отдельно от камеры. По умолчанию «как камера»: Kinect → Kinect,
/// иначе системный микрофон. Повторы и ожидание устройства делает сам источник, здесь — только состояние.
@MainActor @Observable
public final class AudioSourceManager {
    public private(set) var devices: [AudioDeviceInfo] = []
    public private(set) var state: CaptureState = .stopped
    /// Устройство и формат, с которыми запустился текущий источник.
    public private(set) var inputFormat: AudioInputFormat?
    public private(set) var resolved: ResolvedAudioSource

    public var selection: AudioSourceSelection {
        didSet {
            guard selection != oldValue else {
                return
            }
            settings.source = selection
            update()
        }
    }

    /// Камера сейчас — Kinect. Задаёт приложение (Zorko Oko); без картинки (Zvonko) всегда false.
    public var cameraIsKinect = false {
        didSet {
            if cameraIsKinect != oldValue {
                update()
            }
        }
    }

    /// Смена состояния текущего источника (уже на главном потоке).
    @ObservationIgnored public var onStateChange: ((CaptureState, ResolvedAudioSource) -> Void)?

    @ObservationIgnored private let settings: AudioSettingsStore
    @ObservationIgnored private let output: any AudioSourceOutput
    @ObservationIgnored private let deviceProvider: any AudioDeviceProviding
    @ObservationIgnored private let makeSystemSource: (String?) -> any AudioSource
    @ObservationIgnored private let makeKinectSource: (() -> any AudioSource)?
    @ObservationIgnored private var source: (any AudioSource)?
    @ObservationIgnored private var deviceObservation: AnyObject?
    @ObservationIgnored private var started = false

    /// `makeKinectSource` nil — звука Kinect в этой сборке нет (он появится в шаге 5), «как камера» с Kinect
    /// берёт системный микрофон.
    public init(settings: AudioSettingsStore,
                output: any AudioSourceOutput,
                devices: any AudioDeviceProviding,
                makeSystemSource: @escaping (String?) -> any AudioSource,
                makeKinectSource: (() -> any AudioSource)? = nil) {
        self.settings = settings
        self.output = output
        self.deviceProvider = devices
        self.makeSystemSource = makeSystemSource
        self.makeKinectSource = makeKinectSource
        let selection = settings.source
        self.selection = selection
        self.resolved = Self.resolve(selection, cameraIsKinect: false, kinectAvailable: makeKinectSource != nil)
    }

    public var kinectAvailable: Bool { makeKinectSource != nil }

    /// Разбор выбора: «как камера» и Kinect без звука Kinect → системный микрофон по умолчанию.
    nonisolated public static func resolve(_ selection: AudioSourceSelection, cameraIsKinect: Bool,
                                           kinectAvailable: Bool) -> ResolvedAudioSource {
        switch selection {
        case .followCamera:
            cameraIsKinect && kinectAvailable ? .kinect : .system(deviceID: nil)
        case .systemDefault:
            .system(deviceID: nil)
        case .kinect:
            kinectAvailable ? .kinect : .system(deviceID: nil)
        case .device(let id):
            .system(deviceID: id)
        }
    }

    public func start() {
        started = true
        refreshDevices()
        deviceObservation = deviceProvider.observeChanges { [weak self] in
            self?.refreshDevices()
        }
        restart()
    }

    public func shutdown() {
        started = false
        deviceObservation = nil
        source?.stop()
        source = nil
    }

    public func refreshDevices() {
        let list = deviceProvider.available()
        if list != devices {
            devices = list
        }
    }

    /// Выбран микрофон, которого сейчас нет в системе.
    public var selectedDeviceMissing: Bool {
        guard case .device(let id) = selection else {
            return false
        }
        return !devices.contains { $0.id == id }
    }

    /// Имя того, что слушаем, для панели: устройство, если уже открыто, иначе по выбору.
    public var sourceName: String {
        switch resolved {
        case .kinect:
            return "Kinect"
        case .system(let id):
            if let name = inputFormat?.deviceName {
                return name
            }
            if let id {
                return devices.first { $0.id == id }?.name ?? "Отключённый микрофон"
            }
            return "Микрофон по умолчанию"
        }
    }

    /// Строка статуса звука для панели.
    nonisolated public static func statusText(_ state: CaptureState) -> String {
        switch state {
        case .running: "Звук идёт"
        case .starting(let attempt): attempt > 1 ? "Запуск, попытка \(attempt)…" : "Запуск…"
        case .waitingForDevice: "Ждём микрофон"
        case .failed(let message): message
        case .stopped: "Выключен"
        }
    }
}

// MARK: - Private

private extension AudioSourceManager {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    /// Перезапуск только если реально меняется то, что слушаем.
    func update() {
        let newResolved = Self.resolve(selection, cameraIsKinect: cameraIsKinect, kinectAvailable: kinectAvailable)
        guard newResolved != resolved || source == nil else {
            return
        }
        resolved = newResolved
        if started {
            restart()
        }
    }

    func restart() {
        Self.log.notice("switch audio source to \(String(describing: self.resolved), privacy: .public)")
        source?.stop()
        state = .stopped
        inputFormat = nil
        output.sourceChanged()
        let newSource: any AudioSource = switch resolved {
        case .kinect:
            makeKinectSource?() ?? makeSystemSource(nil)
        case .system(let id):
            makeSystemSource(id)
        }
        source = newSource
        let output = self.output
        let handler = AudioCaptureHandler(
            chunk: { chunk in
                output.push(chunk)
            },
            state: { [weak self] state in
                Task { @MainActor in
                    self?.sourceStateChanged(state, from: newSource)
                }
            },
            format: { [weak self] format in
                Task { @MainActor in
                    self?.sourceFormatChanged(format, from: newSource)
                }
            }
        )
        onStateChange?(state, resolved)
        newSource.start(handler: handler)
    }

    /// Состояние от прежнего источника (пришло после переключения) не перебивает текущее.
    func sourceStateChanged(_ newState: CaptureState, from changedSource: any AudioSource) {
        guard changedSource === source, newState != state else {
            return
        }
        Self.log.notice("audio source: \(String(describing: newState), privacy: .public)")
        state = newState
        if newState != .running {
            output.sourceChanged()
        }
        onStateChange?(state, resolved)
    }

    func sourceFormatChanged(_ format: AudioInputFormat, from changedSource: any AudioSource) {
        guard changedSource === source else {
            return
        }
        inputFormat = format
    }
}
