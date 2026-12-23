import Foundation
import Testing
import ZorkoCore
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

final class FakeEffectsTarget: EffectsTarget {
    var effectsConfiguration = EffectsConfiguration()
}

@MainActor
final class EffectsFixture {
    let store = SettingsStore(defaults: makeTestDefaults())
    let target = FakeEffectsTarget()
    let kinect = FakeKinect()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-tests-\(UUID().uuidString)")
    lazy var effects = EffectsController(store: store, target: target, kinect: kinect, backgroundsDirectory: directory)
    lazy var viewModel = EffectsViewModel(
        effects: effects,
        output: OutputController(pipeline: FramePipeline(sink: FakeFrameSink()), settings: store)
    )

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Suite struct EffectsControllerTests {
    /// Глубина Kinect включается только эффектом, которому она нужна, и выключается вместе с ним.
    @Test func depthFollowsEffect() {
        let fixture = EffectsFixture()
        fixture.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(!fixture.kinect.depthEnabled)
        #expect(fixture.target.effectsConfiguration.requirements.isEmpty)

        fixture.effects.settings.background = .blur
        #expect(fixture.kinect.depthEnabled)
        #expect(fixture.target.effectsConfiguration.requirements == [.depth, .personMask])

        fixture.effects.settings.background = .off
        #expect(!fixture.kinect.depthEnabled)
    }

    /// Вебка: глубину не включаем, работает только Vision.
    @Test func webcamUsesVisionOnly() {
        let fixture = EffectsFixture()
        fixture.effects.settings.background = .blur
        fixture.effects.sourceChanged(hasDepth: false, isInfrared: false)
        #expect(!fixture.kinect.depthEnabled)
        #expect(fixture.target.effectsConfiguration.requirements == [.personMask])
    }

    @Test func settingsPersist() {
        let fixture = EffectsFixture()
        fixture.effects.settings.background = .remove
        fixture.effects.settings.depthThreshold = 95
        #expect(fixture.store.effects.background == .remove)
        #expect(fixture.store.effects.depthThreshold == 95)
    }

    /// Своя картинка копируется в папку фонов, и включается замена фона.
    @Test func importBackgroundCopiesFile() throws {
        let fixture = EffectsFixture()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-bg-\(UUID().uuidString).png")
        try Data([1, 2, 3]).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        try fixture.effects.importBackground(from: source)
        guard case .file(let path) = fixture.effects.settings.replacement else {
            Issue.record("замена не включилась")
            return
        }
        #expect(path.hasPrefix(fixture.directory.path))
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(fixture.effects.settings.background == .replace)

        // Повторный выбор убирает прежнюю копию.
        try fixture.effects.importBackground(from: source)
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}

@MainActor
@Suite struct EffectsViewModelTests {
    /// Без глубины порог серый с подсказкой, стена помечена как упрощённая.
    @Test func availabilityBySource() {
        let fixture = EffectsFixture()
        fixture.effects.sourceChanged(hasDepth: false, isInfrared: false)
        #expect(!fixture.viewModel.depthAvailable)
        #expect(fixture.viewModel.depthHint == EffectsViewModel.needsDepthHint)
        #expect(fixture.viewModel.wallIsSimplified)
        #expect(fixture.viewModel.maskSourceText.contains("Vision"))

        fixture.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(fixture.viewModel.depthAvailable)
        #expect(fixture.viewModel.depthHint == nil)
        #expect(!fixture.viewModel.wallIsSimplified)

        fixture.effects.sourceChanged(hasDepth: true, isInfrared: true)
        #expect(fixture.viewModel.maskSourceText.contains("ИК"))
    }

    @Test func bindingsWriteSettings() {
        let fixture = EffectsFixture()
        fixture.viewModel.background = .blur
        fixture.viewModel.blurStrength = 0.8
        fixture.viewModel.invisibleWall = true
        #expect(fixture.effects.settings.background == .blur)
        #expect(fixture.effects.settings.blurStrength == 0.8)
        #expect(fixture.effects.settings.invisibleWall)
        #expect(fixture.viewModel.isBlurStrengthEnabled)
    }

    /// «Зеркальное превью» по умолчанию включено, сохраняется и уходит в конвейер.
    @Test func mirroredPreviewSetting() {
        let fixture = EffectsFixture()
        let pipeline = FramePipeline(sink: FakeFrameSink())
        let output = OutputController(pipeline: pipeline, settings: fixture.store)
        #expect(output.mirrorsPreview)
        #expect(pipeline.mirrorsPreview)
        let viewModel = EffectsViewModel(effects: fixture.effects, output: output)
        viewModel.mirrorsPreview = false
        #expect(!pipeline.mirrorsPreview)
        #expect(!fixture.store.mirrorsPreview)
        #expect(!OutputController(pipeline: FramePipeline(sink: FakeFrameSink()), settings: fixture.store).mirrorsPreview)
    }

    @Test func badImageReportsError() {
        let fixture = EffectsFixture()
        fixture.viewModel.chooseBackground(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).png"))
        #expect(fixture.viewModel.errorMessage != nil)
    }
}

@MainActor
@Suite struct ContainerEffectsTests {
    /// Переключение источника посреди звонка: с вебки на Kinect эффект начинает брать глубину.
    @Test func sourceSwitchUpdatesEffects() async {
        let kinect = FakeKinect()
        let container = AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                                     sink: FakeFrameSink(), kinectDevice: kinect,
                                     makeCamera: { _ in FakeVideoSource() }, listCameras: { [] }, audio: makeTestAudio(), analyzer: nil)
        container.start()
        defer { container.shutdown() }
        container.effects.settings.background = .blur
        #expect(kinect.depthEnabled)

        container.sources.selection = .camera(id: "cam")
        #expect(!kinect.depthEnabled)
        #expect(container.effects.configuration.requirements == [.personMask])

        container.sources.selection = .kinect
        container.kinect.mode = .infrared
        #expect(container.effects.configuration.requirements == [.depth])
    }

    /// «Скоро вернусь» на Kinect: при включённой автоматике глубина запрошена и без эффектов (порог 2,5 м),
    /// при выключенной и на вебке — нет.
    @Test func presenceAutomationRequestsDepthOnKinect() {
        let kinect = FakeKinect()
        let container = AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                                     sink: FakeFrameSink(), kinectDevice: kinect,
                                     makeCamera: { _ in FakeVideoSource() }, listCameras: { [] }, audio: makeTestAudio(),
                                     analyzer: nil, placeholdersDirectory: FileManager.default.temporaryDirectory)
        container.start()
        defer { container.shutdown() }
        #expect(container.effects.configuration.requirements.isEmpty)
        #expect(!kinect.depthEnabled)

        container.placeholders.settings.autoAway = true
        #expect(kinect.depthEnabled)

        container.sources.selection = .camera(id: "cam")
        #expect(!kinect.depthEnabled)
        container.sources.selection = .kinect
        #expect(kinect.depthEnabled)

        container.placeholders.settings.autoAway = false
        #expect(!kinect.depthEnabled)

        // Жесты при вебке: Kinect — датчик с глубиной, реакции снизу по центру; на Kinect — у руки.
        container.sources.selection = .camera(id: "cam")
        container.gestures.settings.enabled = true
        #expect(kinect.depthEnabled)
        #expect(container.sources.isKinectSensing)
        #expect(container.gestureActions.usesFixedPosition)
        container.sources.selection = .kinect
        #expect(!container.sources.isKinectSensing)
        #expect(!container.gestureActions.usesFixedPosition)
        container.gestures.settings.enabled = false
        #expect(!kinect.depthEnabled)
    }
}
