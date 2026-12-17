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

    /// Смена состояния текущего источника (уже на главном потоке).
    @ObservationIgnored public var onStateChange: ((CaptureState, SourceSelection) -> Void)?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let kinect: any KinectDevice
    @ObservationIgnored private let makeCamera: (String) -> any VideoSource
    @ObservationIgnored private let listCameras: () -> [CameraInfo]
    @ObservationIgnored private let output: any SourceOutput
    @ObservationIgnored private var source: (any VideoSource)?
    @ObservationIgnored private var deviceObservers: [NSObjectProtocol] = []

    public init(settings: SettingsStore,
                kinect: any KinectDevice,
                output: any SourceOutput,
                makeCamera: @escaping (String) -> any VideoSource = { SystemCameraSource(cameraID: $0) },
                listCameras: @escaping () -> [CameraInfo] = CameraList.available) {
        self.settings = settings
        self.kinect = kinect
        self.output = output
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

    func restart() {
        Self.log.notice("switch source to \(String(describing: self.selection), privacy: .public)")
        source?.stop()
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
