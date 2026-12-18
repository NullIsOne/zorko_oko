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

/// Что реально открыто после разбора выбора («по умолчанию», отключённый микрофон, Kinect до шага 5).
public enum ResolvedAudioSource: Hashable, Sendable {
    case kinect
    /// Микрофон macOS; nil — системный по умолчанию.
    case system(deviceID: String?)
}

/// Выбор источника звука и его жизненный цикл, отдельно от камеры (смена камеры микрофон не меняет).
/// По умолчанию — системный микрофон macOS. Повторы и ожидание устройства делает сам источник, здесь — только состояние.
@MainActor @Observable
public final class AudioSourceManager {
    /// Микрофоны для списка: настоящие, а виртуальные других приложений — только с `showVirtualDevices`.
    public private(set) var devices: [AudioDeviceInfo] = []
    /// Все, что можно открыть (с виртуальными): чтобы выбранное виртуальное не считалось отключённым.
    public private(set) var allDevices: [AudioDeviceInfo] = []

    /// Показывать в списке виртуальные устройства других приложений (ZoomAudioDevice, Teams).
    public var showVirtualDevices: Bool {
        didSet {
            guard showVirtualDevices != oldValue else {
                return
            }
            settings.showVirtualDevices = showVirtualDevices
            refreshDevices()
        }
    }
    public private(set) var state: CaptureState = .stopped
    /// Устройство и формат, с которыми запустился текущий источник.
    public private(set) var inputFormat: AudioInputFormat?
    public private(set) var resolved: ResolvedAudioSource

    public var selection: AudioSourceSelection {
        didSet {
            guard selection != oldValue else {
                return
            }
            // Kinect без звука Kinect (до шага 5) выбрать нельзя: иначе пункт «Kinect» молча писал бы гарнитуру.
            if selection == .kinect, !kinectAvailable {
                selection = oldValue
                return
            }
            settings.source = selection
            if case .device(let id) = selection {
                settings.sourceDeviceName = allDevices.first { $0.id == id }?.name
            }
            update()
        }
    }

    /// Смена состояния текущего источника (уже на главном потоке).
    @ObservationIgnored public var onStateChange: ((CaptureState, ResolvedAudioSource) -> Void)?
    /// Открылось другое устройство (или закрылось — nil); на главном потоке.
    @ObservationIgnored public var onInputFormatChange: ((AudioInputFormat?) -> Void)?

    @ObservationIgnored private let settings: AudioSettingsStore
    @ObservationIgnored private let output: any AudioSourceOutput
    @ObservationIgnored private let deviceProvider: any AudioDeviceProviding
    @ObservationIgnored private let makeSystemSource: (String?) -> any AudioSource
    @ObservationIgnored private let makeKinectSource: (() -> any AudioSource)?
    @ObservationIgnored private var source: (any AudioSource)?
    @ObservationIgnored private var deviceObservation: AnyObject?
    @ObservationIgnored private var started = false

    /// `makeKinectSource` nil — звука Kinect в этой сборке нет (он появится в шаге 5), пункт Kinect недоступен.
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
        var selection = settings.source
        if selection == .kinect, makeKinectSource == nil {
            selection = .systemDefault
            settings.source = selection
        }
        self.selection = selection
        self.showVirtualDevices = settings.showVirtualDevices
        self.resolved = Self.resolve(selection, kinectAvailable: makeKinectSource != nil)
    }

    public var kinectAvailable: Bool { makeKinectSource != nil }

    /// Разбор выбора: Kinect без звука Kinect → системный микрофон по умолчанию; выбранный микрофон отключён
    /// (`devicePresent` false) → тоже системный, пока он не вернётся. От камеры выбор не зависит.
    nonisolated public static func resolve(_ selection: AudioSourceSelection, kinectAvailable: Bool,
                                           devicePresent: Bool = true) -> ResolvedAudioSource {
        switch selection {
        case .systemDefault:
            .system(deviceID: nil)
        case .kinect:
            kinectAvailable ? .kinect : .system(deviceID: nil)
        case .device(let id):
            devicePresent ? .system(deviceID: id) : .system(deviceID: nil)
        }
    }

    public func start() {
        refreshDevices()
        dropStaleSelection()
        started = true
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
        let all = AudioDeviceFilter.usable(deviceProvider.available())
        let listed = AudioDeviceFilter.listed(all, includeVirtual: showVirtualDevices)
        if all != allDevices {
            allDevices = all
        }
        if listed != devices {
            devices = listed
        }
        // Выбранное виртуальное скрыли переключателем — возвращаемся к «По умолчанию в macOS».
        if case .device(let id) = selection, all.contains(where: { $0.id == id }), !listed.contains(where: { $0.id == id }) {
            selection = .systemDefault
        }
        // Выбранный микрофон отключили или вернули: подставляем системный или возвращаемся к нему.
        update()
    }

    /// Выбран микрофон, которого сейчас нет в системе.
    public var selectedDeviceMissing: Bool {
        guard case .device(let id) = selection else {
            return false
        }
        return !allDevices.contains { $0.id == id }
    }

    /// Выбранный микрофон есть, но в списке скрыт (виртуальный при выключенном переключателе).
    /// Имя выбранного, но сейчас отключённого микрофона.
    public var missingDeviceName: String? {
        guard selectedDeviceMissing else {
            return nil
        }
        return settings.sourceDeviceName ?? "Микрофон"
    }

    /// Выбранный источник недоступен и звук идёт с другого устройства — честно говорим, с какого.
    public var substitutionNote: String? {
        let actual = inputFormat?.deviceName ?? "микрофон по умолчанию"
        if let missing = missingDeviceName {
            return "\(missing) — не подключён, сейчас: \(actual)"
        }
        return nil
    }

    /// Имя того, что слушаем, для панели: устройство, если уже открыто, иначе по выбору.
    public var sourceName: String {
        switch resolved {
        case .kinect:
            return AudioSourceManager.kinectTitle
        case .system(let id):
            if let name = inputFormat?.deviceName {
                return name
            }
            if let id {
                return allDevices.first { $0.id == id }?.name ?? settings.sourceDeviceName ?? "Микрофон"
            }
            return "Микрофон по умолчанию"
        }
    }

    nonisolated public static let kinectTitle = "Kinect (4 микрофона)"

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

    /// Сохранённый с прошлого запуска микрофон, которого больше нет (или он теперь не показывается: служебный
    /// агрегат, виртуальный), — молча возвращаемся к «По умолчанию в macOS».
    func dropStaleSelection() {
        guard case .device(let id) = selection, !devices.contains(where: { $0.id == id }) else {
            return
        }
        Self.log.notice("stored audio device is gone, back to system default")
        selection = .systemDefault
    }

    /// Перезапуск только если реально меняется то, что слушаем.
    func update() {
        let newResolved = Self.resolve(selection, kinectAvailable: kinectAvailable, devicePresent: !selectedDeviceMissing)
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
        onInputFormatChange?(nil)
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
        onInputFormatChange?(format)
    }
}
