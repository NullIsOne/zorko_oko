import Testing
import ZorkoCore
import ZorkoInput
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

@MainActor
@Suite struct NightModeTests {
    func makeContainer(kinect: FakeKinect) -> AppContainer {
        AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                     sink: FakeFrameSink(), kinectDevice: kinect,
                     makeCamera: { _ in FakeVideoSource() }, listCameras: { [] }, audio: makeTestAudio(), analyzer: nil)
    }

    /// Ночной режим переводит Kinect в ИК, выключение — обратно в цвет; «Цвет» в панели выключает его.
    @Test func nightModeDrivesKinectMode() {
        let kinect = FakeKinect()
        let container = makeContainer(kinect: kinect)
        container.effects.settings.nightMode = true
        #expect(kinect.mode == .infrared)
        #expect(container.effects.configuration.isNightActive)

        container.kinect.mode = .color
        #expect(!container.effects.settings.nightMode)
        #expect(!container.effects.configuration.isNightActive)

        // «ИК» в панели без ночного режима — сырая ИК-картинка, как в 0.1.
        container.kinect.mode = .infrared
        #expect(!container.effects.settings.nightMode)
        #expect(!container.effects.configuration.isActive)
    }

    @Test func irBrightnessGoesToKinect() {
        let fixture = EffectsFixture()
        fixture.viewModel.irBrightness = 20
        #expect(fixture.kinect.irBrightness == 20)
        #expect(fixture.store.effects.irBrightness == 20)
    }

    /// Темно 3 с с Kinect в цвете — подсказка; светло — подсказка уходит.
    @Test func darkHintAfterDelay() {
        let fixture = EffectsFixture()
        fixture.effects.sourceChanged(hasDepth: true, isInfrared: false)
        fixture.effects.brightnessChanged(0.05, now: 100)
        #expect(!fixture.effects.darkHint)
        fixture.effects.brightnessChanged(0.05, now: 103.5)
        #expect(fixture.effects.darkHint)
        #expect(fixture.viewModel.showsDarkHint)
        fixture.effects.brightnessChanged(0.3, now: 104)
        #expect(!fixture.effects.darkHint)
    }

    /// Автопереключение (по умолчанию выключено) включает ночной режим само.
    @Test func autoSwitchWhenDark() {
        let fixture = EffectsFixture()
        #expect(!fixture.effects.settings.nightAutoSwitch)
        fixture.effects.settings.nightAutoSwitch = true
        fixture.effects.sourceChanged(hasDepth: true, isInfrared: false)
        fixture.effects.brightnessChanged(0.05, now: 10)
        fixture.effects.brightnessChanged(0.05, now: 14)
        #expect(fixture.effects.settings.nightMode)
        #expect(!fixture.effects.darkHint)
    }

    /// С вебкой подсказки нет: ночной режим только для Kinect.
    @Test func noDarkHintForWebcam() {
        let fixture = EffectsFixture()
        fixture.effects.sourceChanged(hasDepth: false, isInfrared: false)
        fixture.effects.brightnessChanged(0.01, now: 0)
        fixture.effects.brightnessChanged(0.01, now: 10)
        #expect(!fixture.effects.darkHint)
    }
}

@MainActor
@Suite struct PrivacyViewModelTests {
    @Test func availabilityBySource() {
        let fixture = EffectsFixture()
        fixture.effects.sourceChanged(hasDepth: false, isInfrared: false)
        fixture.viewModel.privacy = .hologram
        #expect(!fixture.viewModel.hologramAvailable)
        #expect(fixture.viewModel.privacyHint == EffectsViewModel.needsDepthForHologramHint)
        #expect(!fixture.viewModel.backgroundOverridden)
        #expect(!fixture.viewModel.nightAvailable)
        #expect(fixture.viewModel.nightHint == EffectsViewModel.needsKinectHint)

        fixture.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(fixture.viewModel.privacyHint == nil)
        #expect(fixture.viewModel.backgroundOverridden)
        #expect(fixture.kinect.depthEnabled)
    }

    /// Силуэт на вебке работает по Vision, глубина не нужна.
    @Test func silhouetteOnWebcamUsesVision() {
        let fixture = EffectsFixture()
        fixture.effects.sourceChanged(hasDepth: false, isInfrared: false)
        fixture.viewModel.privacy = .silhouette
        #expect(fixture.target.effectsConfiguration.requirements == [.personMask])
        #expect(!fixture.kinect.depthEnabled)
    }
}
