import Foundation
import Testing
import ZorkoTestSupport
import ZvonkoKit
@testable import ZorkoApp

/// Мьют микрофона в приложении: доходит до субтитров и конвейера звука, не переживает перезапуск.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct MicrophoneMuteTests {
    func container(_ defaults: UserDefaults) -> AppContainer {
        AppContainer(settings: SettingsStore(defaults: defaults),
                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                     sink: FakeFrameSink(), kinectDevice: FakeKinect(),
                     makeCamera: { _ in FakeVideoSource() }, listCameras: { [] },
                     audio: makeTestAudio(settings: AudioSettingsStore(defaults: defaults)), analyzer: nil)
    }

    /// Мьют (кнопка или жест) — звук в звонок тишиной, субтитры молчат; анмьют — всё снова.
    @Test func muteReachesSubtitlesAndPipeline() {
        let app = container(makeTestDefaults())
        #expect(!app.audio.controller.isMuted)
        #expect(!app.subtitles.microphoneMuted)
        app.audio.controller.toggleMute()
        #expect(app.audio.controller.processor.pipeline.isMuted)
        #expect(app.subtitles.microphoneMuted)
        app.audio.controller.toggleMute()
        #expect(!app.audio.controller.processor.pipeline.isMuted)
        #expect(!app.subtitles.microphoneMuted)
    }

    /// Мьют не сохраняется: настройки не меняются, после перезапуска мьюта нет.
    @Test func muteNotPersisted() {
        let defaults = makeTestDefaults()
        let first = container(defaults)
        let before = defaults.dictionaryRepresentation().keys.sorted()
        first.audio.controller.isMuted = true
        #expect(defaults.dictionaryRepresentation().keys.sorted() == before)
        let restarted = container(defaults)
        #expect(!restarted.audio.controller.isMuted)
        #expect(!restarted.subtitles.microphoneMuted)
    }
}
