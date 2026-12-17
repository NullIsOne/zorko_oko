import Foundation
import os
import ZorkoCore
import ZorkoInput
import ZorkoInputKinect
import ZorkoOutput
import ZorkoProcessing
import ZorkoVision

/// Собирает модули и сервисы и связывает конвейер: источник → обработка → виртуальная камера.
/// Зависимости приходят через `init`, поэтому в тестах вместо Kinect, вебки и камеры — фейки.
@MainActor
public final class AppContainer {
    public let settings: SettingsStore
    public let permissions: PermissionsService
    public let sources: SourceManager
    public let kinect: KinectControls
    public let output: OutputController
    public let effects: EffectsController

    private let pipeline: FramePipeline

    public init(settings: SettingsStore,
                permissions: PermissionsService,
                sink: any FrameSink,
                kinectDevice: any KinectDevice,
                makeCamera: @escaping (String) -> any VideoSource,
                listCameras: @escaping () -> [CameraInfo],
                analyzer: FrameAnalyzer? = PersonMaskAnalyzer(),
                backgroundsDirectory: URL = EffectsController.defaultBackgroundsDirectory) {
        let pipeline = FramePipeline(sink: sink, analyzer: analyzer)
        self.settings = settings
        self.permissions = permissions
        self.pipeline = pipeline
        self.output = OutputController(pipeline: pipeline, settings: settings)
        self.kinect = KinectControls(device: kinectDevice, settings: settings)
        self.sources = SourceManager(settings: settings, kinect: kinectDevice, output: pipeline,
                                     makeCamera: makeCamera, listCameras: listCameras)
        self.effects = EffectsController(store: settings, target: pipeline, depthDevice: kinectDevice,
                                         backgroundsDirectory: backgroundsDirectory)
        bind()
    }

    /// Настоящие устройства. `usesOwnExtension` — выводить в своё расширение «Zorko Camera», а не в OBS.
    public static func live(usesOwnExtension: Bool) -> AppContainer {
        let settings = SettingsStore()
        let sink: any FrameSink = usesOwnExtension ? ZorkoCameraSink() : ObsVirtualCameraSink()
        return AppContainer(settings: settings,
                            permissions: PermissionsService(),
                            sink: sink,
                            kinectDevice: KinectSource(mode: settings.kinectMode),
                            makeCamera: { SystemCameraSource(cameraID: $0) },
                            listCameras: CameraList.available)
    }

    public func start() {
        // Для отчёта 0.1: нужен ли Kinect разрешение «Камера» (ожидаем, что нет — он идёт через libusb).
        Self.log.notice("camera permission at start: \(self.permissions.cameraStatus.rawValue)")
        output.start()
        sources.start()
    }

    public func shutdown() {
        sources.shutdown()
        output.shutdown()
    }
}

// MARK: - Private

private extension AppContainer {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "source")

    func bind() {
        output.onOutputInUse = { [weak self] inUse in
            self?.kinect.outputInUseChanged(inUse)
        }
        sources.onStateChange = { [weak self] state, selection in
            self?.kinect.kinectRunningChanged(selection == .kinect && state == .running)
            self?.updateEffectsSource()
        }
        kinect.onModeChange = { [weak self] _ in
            self?.updateEffectsSource()
        }
        updateEffectsSource()
    }

    /// Глубина есть только у Kinect; в ИК края маски только по глубине.
    func updateEffectsSource() {
        let isKinect = sources.selection == .kinect
        effects.sourceChanged(hasDepth: isKinect, isInfrared: isKinect && kinect.mode == .infrared)
    }
}
