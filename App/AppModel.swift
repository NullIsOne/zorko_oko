import AVFoundation
import CoreGraphics
import Foundation
import Observation
import os
import ZorkoCore
import ZorkoShared

private let sourceLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "source")
private let sinkLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "sink")

enum SourceSelection: Hashable, Codable, Sendable {
    case kinect
    case camera(id: String)
}

/// Состояние приложения и управление источником. Источник меняется на лету:
/// виртуальная камера в звонке остаётся той же, меняется только картинка.
@MainActor @Observable
final class AppModel {
    /// Куда выводим картинку. Пока своё расширение не подписать бесплатным Apple ID,
    /// по умолчанию выводим в OBS Virtual Camera (см. «Мост через OBS» в docs/stages/0.1-plan.md).
    /// Сборка с ZORKO_CAMERA_EXTENSION выводит в своё расширение «Zorko Camera».
    static let usesOwnExtension: Bool = {
        #if ZORKO_CAMERA_EXTENSION
        true
        #else
        false
        #endif
    }()

    let installer = ExtensionInstaller()
    let cameraPermission = CameraPermission()
    @ObservationIgnored let sink: FrameSink = AppModel.usesOwnExtension ? ZorkoCameraSink() : ObsVirtualCameraSink()

    // Состояние для UI.
    private(set) var cameras: [CameraInfo] = []
    private(set) var sourceState: CaptureState = .stopped
    private(set) var motorAvailable = false
    private(set) var cameraConnected = false
    private(set) var preview: CGImage?
    private(set) var stats = FramePipeline.Stats(fps: 0, inputWidth: 0, inputHeight: 0)

    // Настройки (сохраняются в UserDefaults).
    var selection: SourceSelection {
        didSet {
            guard selection != oldValue else {
                return
            }
            save(selection, forKey: Keys.selection)
            restartSource()
        }
    }

    var kinectMode: KinectVideoMode {
        didSet {
            defaults.set(kinectMode.rawValue, forKey: Keys.kinectMode)
            kinect.mode = kinectMode
        }
    }

    var outputFormat: OutputFormat {
        didSet {
            defaults.set(outputFormat.rawValue, forKey: Keys.outputFormat)
            pipeline.outputFormat = outputFormat
        }
    }

    /// Светодиод Kinect мигает красным, пока камеру читает звонок, и горит зелёным в покое.
    var recordingIndicator: Bool {
        didSet {
            defaults.set(recordingIndicator, forKey: Keys.recordingIndicator)
            updateIndicator()
        }
    }

    var tilt: Double = 0

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let pipeline: FramePipeline
    @ObservationIgnored private let kinect: KinectSource
    @ObservationIgnored private var source: CaptureSource?
    @ObservationIgnored private var deviceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var outputInUse: Bool?

    init() {
        let stored = UserDefaults.standard
        let mode = KinectVideoMode(rawValue: stored.string(forKey: Keys.kinectMode) ?? "") ?? .color
        selection = Self.load(SourceSelection.self, forKey: Keys.selection) ?? .kinect
        kinectMode = mode
        outputFormat = OutputFormat(rawValue: stored.string(forKey: Keys.outputFormat) ?? "") ?? .hd720
        recordingIndicator = stored.object(forKey: Keys.recordingIndicator) as? Bool ?? true
        kinect = KinectSource(mode: mode)
        pipeline = FramePipeline(sink: sink)
        if !sink.formats.contains(outputFormat) {
            outputFormat = sink.formats[0]
        }
    }

    // MARK: - Состояние для UI

    var cameraName: String { sink.cameraName }
    var outputFormats: [OutputFormat] { sink.formats }

    /// Выбрана вебка, а разрешения «Камера» нет: в панели показываем, где его включить.
    var cameraPermissionBlocksSource: Bool {
        guard case .camera = selection else {
            return false
        }
        return cameraPermission.status == .denied || cameraPermission.status == .restricted
    }

    /// Имя выбранной вебки для панели.
    var selectedCameraName: String {
        guard case .camera(let id) = selection else {
            return "Kinect"
        }
        return cameras.first { $0.id == id }?.name ?? "Отключённая камера"
    }

    /// «640 × 480 · 30 к/с» — что реально приходит от источника.
    var inputDescription: String {
        guard sourceState == .running, stats.inputWidth > 0 else {
            return "—"
        }
        return String(format: "%d × %d · %.0f к/с", stats.inputWidth, stats.inputHeight, stats.fps)
    }

    var selectedCameraMissing: Bool {
        guard case .camera(let id) = selection else {
            return false
        }
        return !cameras.contains { $0.id == id }
    }

    var sourceStatusText: String {
        switch sourceState {
        case .running: String(format: "Кадры идут, %.0f к/с", stats.fps)
        case .starting(let attempt): attempt > 1 ? "Запуск, попытка \(attempt)…" : "Запуск…"
        case .waitingForDevice: "Ждём устройство"
        case .failed(let message): message
        case .stopped: "Выключен"
        }
    }

    // MARK: - Управление

    /// Запуск после появления UI: конвейер, установка расширения (если своё), источник.
    func start() {
        // Для отчёта 0.1: нужен ли Kinect разрешение «Камера» (ожидаем, что нет — он идёт через libusb).
        sourceLog.notice("camera permission at start: \(self.cameraPermission.status.rawValue)")
        pipeline.outputFormat = outputFormat
        bindCallbacks()
        pipeline.start()
        if Self.usesOwnExtension {
            installer.activate()
        }
        refreshCameras()
        observeCameraList()
        restartSource()
    }

    func shutdown() {
        source?.stop()
        // Дождаться закрытия Kinect, чтобы светодиод вернулся в зелёный, а не остался красным.
        kinect.stopAndWait(timeout: 1)
        pipeline.shutdown()
    }

    func applyTilt() {
        kinect.setTilt(degrees: tilt)
    }

    func retryMotor() {
        kinect.retryMotor()
    }

    func refreshCameras() {
        cameras = CameraList.available()
    }
}

// MARK: - Private

private extension AppModel {
    enum Keys {
        static let selection = "source.selection"
        static let kinectMode = "kinect.mode"
        static let outputFormat = "output.format"
        static let recordingIndicator = "kinect.recordingIndicator"
    }

    /// Колбэки конвейера и Kinect приходят не на главном потоке.
    func bindCallbacks() {
        pipeline.onPreview = { [weak self] image in
            Task { @MainActor in self?.preview = image }
        }
        pipeline.onStats = { [weak self] stats in
            Task { @MainActor in
                if let self, self.stats != stats {
                    self.stats = stats
                }
            }
        }
        pipeline.onSinkConnection = { [weak self] connected in
            sourceLog.notice("sink connected: \(connected)")
            Task { @MainActor in self?.cameraConnected = connected }
        }
        pipeline.onOutputInUse = { [weak self] inUse in
            sinkLog.notice("output in use: \(inUse.map(String.init) ?? "unknown", privacy: .public)")
            Task { @MainActor in
                self?.outputInUse = inUse
                self?.updateIndicator()
            }
        }
        kinect.onMotorAvailability = { [weak self] available in
            Task { @MainActor in
                guard let self else {
                    return
                }
                self.motorAvailable = available
            }
        }
    }

    func observeCameraList() {
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            deviceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshCameras() }
            })
        }
    }

    func restartSource() {
        sourceLog.notice("switch source to \(String(describing: self.selection), privacy: .public)")
        source?.stop()
        sourceState = .stopped
        let newSource: CaptureSource = switch selection {
        case .kinect:
            kinect
        case .camera(let id):
            SystemCameraSource(cameraID: id)
        }
        source = newSource
        let pipeline = self.pipeline
        let handler = CaptureHandler(
            frame: { frame in pipeline.push(frame) },
            state: { [weak self] state in
                Task { @MainActor in self?.sourceStateChanged(state, from: newSource) }
            }
        )
        updatePlaceholder()
        newSource.start(handler: handler)
    }

    func sourceStateChanged(_ state: CaptureState, from changedSource: CaptureSource) {
        guard changedSource === source else {
            return
        }
        sourceLog.notice("source \(String(describing: self.selection), privacy: .public): \(String(describing: state), privacy: .public)")
        sourceState = state
        updatePlaceholder()
        updateIndicator()
    }

    /// Звонок читает камеру → мигает красным. Если это определить нельзя (см. `FrameSink.isOutputInUse`),
    /// считаем «идёт запись», пока Kinect отдаёт кадры. Индикатор выключен → ровный зелёный.
    func updateIndicator() {
        let inUse = outputInUse ?? (selection == .kinect && sourceState == .running)
        kinect.setIndicator(recordingIndicator && inUse ? .recording : .idle)
    }

    func updatePlaceholder() {
        let name: String = switch selection {
        case .kinect: "Kinect"
        case .camera(let id): cameras.first { $0.id == id }?.name ?? "Камера"
        }
        let placeholder: FramePipeline.Placeholder? = switch sourceState {
        case .running:
            nil
        case .starting:
            .init(title: "\(name): запуск…", subtitle: "Картинка появится через пару секунд")
        case .waitingForDevice:
            .init(title: "\(name) не подключён",
                  subtitle: "Подключите устройство — картинка вернётся сама")
        case .failed(let message):
            .init(title: "\(name) не работает", subtitle: message)
        case .stopped:
            .init(title: "Источник выключен", subtitle: "Выберите источник в панели Zorko Oko")
        }
        pipeline.setPlaceholder(placeholder)
    }

    func save(_ value: some Encodable, forKey key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    static func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}
