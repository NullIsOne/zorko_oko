import CoreGraphics
import Foundation
import Observation
import ZorkoApp
import ZorkoCore
import ZorkoInput
import ZvonkoKit

/// Тонкий фасад для нынешних экранов (панель и мастер): всё состояние и логика — в сервисах `AppContainer`.
/// По экранам он делится в 0.9 (дизайн приложения), новые экраны получают свои модели через `init` (как `EffectsViewModel`).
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
    /// Файлы эффектов открыли из Finder: меняется каждый раз, чтобы строка меню показала окно «Эффекты».
    private(set) var openedEffectFiles = 0
    @ObservationIgnored let container: AppContainer
    /// Модель окна «Эффекты» (новый паттерн: своя модель через `init`).
    @ObservationIgnored let effects: EffectsViewModel
    /// Модель раздела «Свои эффекты».
    @ObservationIgnored let customEffects: CustomEffectsViewModel
    /// Модель окна «Звук» и строки микрофона в панели.
    @ObservationIgnored let audio: AudioViewModel
    /// Модель раздела «Жесты» и превью «Скелет» окна «Эффекты».
    @ObservationIgnored let gestures: GesturesViewModel
    /// Модель раздела «Субтитры» и строки в панели.
    @ObservationIgnored let subtitles: SubtitlesViewModel
    /// Модель раздела «Осанка».
    @ObservationIgnored let posture: PostureViewModel

    init(container: AppContainer = .live(usesOwnExtension: AppModel.usesOwnExtension)) {
        self.container = container
        self.effects = EffectsViewModel(effects: container.effects, output: container.output)
        self.customEffects = CustomEffectsViewModel(library: container.effectLibrary, effects: container.effects,
                                                    output: container.output, capture: container.frameCapturer)
        self.audio = AudioViewModel(audio: container.audio)
        self.gestures = GesturesViewModel(gestures: container.gestures, effects: container.effects,
                                          output: container.output, sources: container.sources,
                                          sensor: container.sensorPreview, drawing: container.drawing,
                                          palmItem: container.palmItem)
        self.subtitles = SubtitlesViewModel(controller: container.subtitles)
        self.posture = PostureViewModel(controller: container.posture)
    }

    var permissions: PermissionsService { container.permissions }

    // MARK: - Источник

    var selection: SourceSelection {
        get { container.sources.selection }
        set { container.sources.selection = newValue }
    }

    var cameras: [CameraInfo] { container.sources.cameras }
    var sourceState: CaptureState { container.sources.state }
    var selectedCameraName: String { container.sources.selectedName }
    var selectedCameraMissing: Bool { container.sources.selectedCameraMissing }

    var sourceStatusText: String {
        SourceManager.statusText(sourceState, fps: container.output.stats.fps)
    }

    /// Выбрана вебка, а разрешения «Камера» нет: в панели показываем, где его включить.
    var cameraPermissionBlocksSource: Bool {
        guard case .camera = selection else {
            return false
        }
        return permissions.isCameraDenied
    }

    /// «640 × 480 · 30 к/с» — что реально приходит от источника (вход, до эффектов).
    var inputDescription: String {
        let stats = container.output.stats
        guard sourceState == .running, stats.inputWidth > 0 else {
            return "—"
        }
        return String(format: "%d × %d · %.0f к/с", stats.inputWidth, stats.inputHeight, stats.fps)
    }

    /// Размер кадра источника (для рамок поверх превью).
    var inputSize: CGSize {
        let stats = container.output.stats
        return CGSize(width: stats.inputWidth, height: stats.inputHeight)
    }

    // MARK: - Kinect

    var kinectMode: VideoMode {
        get { container.kinect.mode }
        set { container.kinect.mode = newValue }
    }

    var tilt: Double {
        get { container.kinect.tilt }
        set { container.kinect.tilt = newValue }
    }

    var recordingIndicator: Bool {
        get { container.kinect.recordingIndicator }
        set { container.kinect.recordingIndicator = newValue }
    }

    var motorAvailable: Bool { container.kinect.motorAvailable }
    var tiltRange: ClosedRange<Double> { container.kinect.tiltRange }

    // MARK: - Вывод

    var outputFormat: OutputFormat {
        get { container.output.outputFormat }
        set { container.output.outputFormat = newValue }
    }

    var cameraName: String { container.output.cameraName }
    var outputFormats: [OutputFormat] { container.output.formats }
    var cameraConnected: Bool { container.output.cameraConnected }

    /// Статус вывода в камеру: к/с после обработки, а не к/с источника.
    var outputStatusText: String {
        OutputController.connectedStatusText(container.output.stats)
    }
    var preview: CGImage? { container.output.preview }

    /// Панель открыли или закрыли: превью нужно, только пока его видно.
    func previewVisibilityChanged(_ isVisible: Bool) {
        container.output.previewVisibilityChanged(isVisible)
    }

    // MARK: - Управление

    /// Запуск после появления UI: конвейер, установка расширения (если своё), источник.
    func start() {
        if Self.usesOwnExtension {
            installer.activate()
        }
        container.start()
    }

    func shutdown() {
        container.shutdown()
    }

    /// Двойной клик по `.zorkoeffect` в Finder: превью и «Добавить» — в окне «Эффекты».
    func openEffectFiles(_ urls: [URL]) {
        openedEffectFiles += 1
        customEffects.open(urls)
    }

    func applyTilt() {
        container.kinect.applyTilt()
    }

    func retryMotor() {
        container.kinect.retryMotor()
    }

    func refreshCameras() {
        container.sources.refreshCameras()
    }
}
