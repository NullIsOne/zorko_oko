import AVFoundation
import Observation
import os
import ZorkoCore
import ZorkoInput
import ZorkoProcessing

/// Куда SourceManager отдаёт кадры и заглушку. В приложении это `FramePipeline`, в тестах — фейк.
public protocol SourceOutput: AnyObject, Sendable {
    func push(_ frame: VideoFrame)
    func setPlaceholder(_ placeholder: FramePipeline.Placeholder?)
    /// Затемнить кадр (смена источника жестом) или вернуть.
    func setDimmed(_ dimmed: Bool)
}

extension FramePipeline: SourceOutput {}

/// Выбор источника и его жизненный цикл: запуск, перезапуск при смене, состояние, заглушка с причиной.
/// Повторы запуска и ожидание устройства делает сам источник, SourceManager показывает их состояние.
/// Источник меняется на лету: виртуальная камера в звонке остаётся той же, меняется только картинка.
@MainActor @Observable
public final class SourceManager {
    public private(set) var cameras: [CameraInfo] = []
    public private(set) var state: CaptureState = .stopped

    public var selection: SourceSelection {
        didSet {
            guard selection != oldValue else {
                return
            }
            settings.selection = selection
            restart()
        }
    }

    /// Kinect — датчик жестов в фоне, пока выбрана вебка (иначе свайпом на вебку уйти можно, а вернуться нельзя).
    /// Включается, пока жесты включены; кадры Kinect тогда идут в `onSensorFrame`, а не в звонок.
    public var kinectSensorWanted = false {
        didSet {
            if kinectSensorWanted != oldValue {
                updateSensor()
            }
        }
    }
    /// Kinect сейчас работает датчиком жестов.
    public private(set) var isKinectSensing = false
    /// Датчик терял Kinect, пока работает вебка: так бывает, когда вебка и Kinect на одном USB-хабе и глубине
    /// не хватает полосы (журнал 22.12: глубина встаёт, как только запускается вебка). Сбрасывается, когда
    /// датчик выключают.
    public private(set) var sensorLosesKinect = false

    /// Смена состояния текущего источника (уже на главном потоке).
    @ObservationIgnored public var onStateChange: ((CaptureState, SourceSelection) -> Void)?
    /// Кадр Kinect-датчика (на потоке устройства).
    @ObservationIgnored public var onSensorFrame: (@Sendable (VideoFrame) -> Void)?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let kinect: any KinectDevice
    @ObservationIgnored private let makeCamera: (String) -> any VideoSource
    @ObservationIgnored private let listCameras: () -> [CameraInfo]
    @ObservationIgnored private let output: any SourceOutput
    @ObservationIgnored private let schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    @ObservationIgnored private var source: (any VideoSource)?
    /// Смена жестом: кадр затемнён, ждём новый источник.
    @ObservationIgnored private var switchingDimmed = false
    /// Датчик в этот раз уже давал кадры.
    @ObservationIgnored private var sensorRan = false
    @ObservationIgnored private var deviceObservers: [NSObjectProtocol] = []

    public init(settings: SettingsStore,
                kinect: any KinectDevice,
                output: any SourceOutput,
                makeCamera: @escaping (String) -> any VideoSource = { SystemCameraSource(cameraID: $0) },
                listCameras: @escaping () -> [CameraInfo] = CameraList.available,
                schedule: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = SourceManager.mainAfter) {
        self.settings = settings
        self.kinect = kinect
        self.output = output
        self.schedule = schedule
        self.makeCamera = makeCamera
        self.listCameras = listCameras
        self.selection = settings.selection
    }

    /// Имя выбранного источника для панели и заглушки.
    public var selectedName: String {
        guard case .camera(let id) = selection else {
            return "Kinect"
        }
        return cameras.first { $0.id == id }?.name ?? "Отключённая камера"
    }

    /// Выбрана вебка, которой сейчас нет в системе.
    public var selectedCameraMissing: Bool {
        guard case .camera(let id) = selection else {
            return false
        }
        return !cameras.contains { $0.id == id }
    }

    public var isKinectRunning: Bool { selection == .kinect && state == .running }

    public func start() {
        refreshCameras()
        observeCameraList()
        restart()
    }

    public func shutdown() {
        source?.stop()
        // Дождаться закрытия Kinect, чтобы светодиод вернулся в зелёный, а не остался красным.
        kinect.stopAndWait(timeout: 1)
    }

    public func refreshCameras() {
        cameras = listCameras()
    }

    /// Порядок смены жестом: Kinect, затем подключённые вебки.
    public var switchOrder: [SourceSelection] {
        [.kinect] + cameras.map { .camera(id: $0.id) }
    }

    /// Выполнить на главном потоке через `delay` секунд (по умолчанию для смены жестом).
    nonisolated public static func mainAfter(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated(action)
        }
    }

    /// Строка статуса источника для панели.
    nonisolated public static func statusText(_ state: CaptureState, fps: Double) -> String {
        switch state {
        case .running: String(format: "Даёт кадры, %.0f к/с", fps)
        case .starting(let attempt): attempt > 1 ? "Запуск, попытка \(attempt)…" : "Запуск…"
        case .waitingForDevice: "Ждём устройство"
        case .failed(let message): message
        case .stopped: "Выключен"
        }
    }

    /// Заглушка в камере, пока источник не даёт кадров; nil — кадры идут.
    nonisolated public static func placeholder(for state: CaptureState, sourceName name: String) -> FramePipeline.Placeholder? {
        switch state {
        case .running:
            nil
        case .starting:
            .init(title: "\(name): запуск…", subtitle: "Картинка появится через пару секунд")
        case .waitingForDevice:
            .init(title: "\(name) не подключён", subtitle: "Подключите устройство — картинка вернётся сама")
        case .failed(let message):
            .init(title: "\(name) не работает", subtitle: message)
        case .stopped:
            .init(title: "Источник выключен", subtitle: "Выберите источник в панели Zorko Oko")
        }
    }
}

extension SourceManager: SourceSwitching {
    /// Следующий или предыдущий источник по кругу (`switchOrder`) через затемнение: кадр гаснет, источник
    /// меняется, новый появляется из темноты, когда даст кадры. В звонке камеру перевыбирать не нужно.
    public func switchSource(by step: Int) {
        let order = switchOrder
        guard order.count > 1, !switchingDimmed else {
            return
        }
        let index = order.firstIndex(of: selection) ?? 0
        let target = order[((index + step) % order.count + order.count) % order.count]
        Self.log.notice("gesture switch to \(String(describing: target), privacy: .public)")
        switchingDimmed = true
        output.setDimmed(true)
        schedule(FramePipeline.awayTransition) { [weak self] in
            self?.selection = target
        }
    }
}

// MARK: - Private

private extension SourceManager {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "source")

    func observeCameraList() {
        guard deviceObservers.isEmpty else {
            return
        }
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            deviceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshCameras()
                }
            })
        }
    }

    /// Kinect между источником и датчиком не останавливается: устройство остаётся открытым, меняется только,
    /// куда идут его кадры (`start` с новым обработчиком). Иначе закрытие и тут же открытие Kinect — гонка,
    /// а глубина каждый раз запускается заново.
    func restart() {
        Self.log.notice("switch source to \(String(describing: self.selection), privacy: .public)")
        let kinectBecomesSensor = source === kinect && kinectSensorWanted && selection != .kinect
        if !kinectBecomesSensor {
            source?.stop()
        }
        if selection == .kinect, isKinectSensing {
            // Kinect из датчика становится источником: обработчик заменится ниже, устройство не трогаем.
            isKinectSensing = false
            sensorLosesKinect = false
        }
        state = .stopped
        let newSource: any VideoSource = switch selection {
        case .kinect:
            kinect
        case .camera(let id):
            makeCamera(id)
        }
        source = newSource
        let output = self.output
        let handler = CaptureHandler(
            frame: { frame in
                output.push(frame)
            },
            state: { [weak self] state in
                Task { @MainActor in
                    self?.sourceStateChanged(state, from: newSource)
                }
            }
        )
        stateDidChange()
        newSource.start(handler: handler)
        updateSensor()
    }

    /// Kinect-датчик нужен, пока жесты включены и источник — вебка.
    func updateSensor() {
        let wanted = kinectSensorWanted && selection != .kinect
        guard wanted != isKinectSensing else {
            return
        }
        isKinectSensing = wanted
        Self.log.notice("kinect gesture sensor \(wanted ? "on" : "off", privacy: .public)")
        guard wanted else {
            sensorLosesKinect = false
            kinect.stop()
            return
        }
        let sensor = onSensorFrame
        sensorRan = false
        kinect.start(handler: CaptureHandler(frame: { frame in sensor?(frame) }, state: { [weak self] state in
            Task { @MainActor in
                self?.sensorStateChanged(state)
            }
        }))
    }

    /// Датчик был запущен и снова запускается — Kinect потерян (обычно глубине не хватило полосы USB).
    func sensorStateChanged(_ state: CaptureState) {
        guard isKinectSensing else {
            return
        }
        if state == .running {
            sensorRan = true
        } else if sensorRan, !sensorLosesKinect {
            Self.log.notice("kinect gesture sensor lost: \(String(describing: state), privacy: .public)")
            sensorLosesKinect = true
        }
    }

    /// Состояние от прежнего источника (пришло после переключения) не перебивает текущее.
    func sourceStateChanged(_ newState: CaptureState, from changedSource: any VideoSource) {
        guard changedSource === source else {
            return
        }
        let selection = String(describing: self.selection)
        Self.log.notice("source \(selection, privacy: .public): \(String(describing: newState), privacy: .public)")
        state = newState
        stateDidChange()
    }

    func stateDidChange() {
        if switchingDimmed, state == .running {
            // Новый источник даёт кадры — выводим из темноты.
            switchingDimmed = false
            output.setDimmed(false)
        }
        output.setPlaceholder(Self.placeholder(for: state, sourceName: placeholderName))
        onStateChange?(state, selection)
    }

    /// В заглушке у отключённой вебки нет имени — пишем просто «Камера».
    var placeholderName: String {
        guard case .camera(let id) = selection else {
            return "Kinect"
        }
        return cameras.first { $0.id == id }?.name ?? "Камера"
    }
}
