import Foundation
import Testing
import ZorkoCore
import ZorkoProcessing
import ZvonkoProcessing
import ZvonkoSpeech
import ZorkoTestSupport
import ZvonkoTestSupport
@testable import ZorkoApp

/// Субтитры: настройки, разрешение и распознаватель на фейке.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SubtitleControllerTests {
    /// Разрешение «Распознавание речи» на подставных ответах: сколько раз спросили и открыли настройки.
    @MainActor
    final class PermissionScript {
        var status: SpeechPermission.Status
        var answer: SpeechPermission.Status
        var requests = 0
        var settingsOpened = 0

        init(status: SpeechPermission.Status, answer: SpeechPermission.Status = .authorized) {
            self.status = status
            self.answer = answer
        }

        func make() -> SpeechPermission {
            SpeechPermission(readStatus: { self.status }, requestAccess: {
                self.requests += 1
                self.status = self.answer
                return self.answer
            }, openSettings: { self.settingsOpened += 1 })
        }
    }

    struct Fixture {
        let store: SettingsStore
        let renderer: SubtitleRenderer
        let pipeline: AudioPipeline
        let script: PermissionScript
        let controller: SubtitleController
        let made: Box<[(SubtitleLanguage, FakeSpeechTranscriber)]>
    }

    func fixture(status: SpeechPermission.Status = .notDetermined, store: SettingsStore? = nil,
                 error: SpeechTranscriberError? = nil) -> Fixture {
        let store = store ?? SettingsStore(defaults: makeTestDefaults())
        let renderer = SubtitleRenderer()
        let pipeline = AudioPipeline(settings: .off)
        let script = PermissionScript(status: status)
        let made = Box<[(SubtitleLanguage, FakeSpeechTranscriber)]>([])
        let controller = SubtitleController(store: store, renderer: renderer, pipeline: pipeline,
                                            permission: script.make()) { language in
            let fake = FakeSpeechTranscriber(error: error)
            made.value.append((language, fake))
            return fake
        }
        return Fixture(store: store, renderer: renderer, pipeline: pipeline, script: script, controller: controller,
                       made: made)
    }

    /// По умолчанию выключены: ничего не спрашивается, звук не отводится.
    @Test func offByDefault() async {
        let fixture = fixture()
        fixture.controller.start()
        await fixture.controller.waitForTransition()
        #expect(fixture.controller.state == .off)
        #expect(fixture.script.requests == 0)
        #expect(fixture.pipeline.speechTap == nil)
        #expect(fixture.made.value.isEmpty)
    }

    /// Включили — спросили разрешение, запустили распознаватель и отвели звук; выключили — всё остановлено.
    @Test func enableRequestsPermissionAndTapsAudio() async throws {
        let fixture = fixture()
        fixture.controller.settings.enabled = true
        await fixture.controller.waitForTransition()
        #expect(fixture.script.requests == 1)
        #expect(fixture.controller.state == .running)
        #expect(fixture.pipeline.speechTap != nil)
        let fake = try #require(fixture.made.value.first?.1)
        #expect(fixture.made.value.first?.0 == .auto)
        #expect(fake.isRunning)

        // Звук конвейера доходит до распознавателя (16 кГц: втрое меньше сэмплов).
        for index in 0 ..< 10 {
            fixture.pipeline.processLevels(AudioChunk(samples: [Float](repeating: 0.1, count: 480), channelCount: 1,
                                                      sampleRate: 48000, time: Double(index) * 0.01))
        }
        fixture.pipeline.speechTap?.drain()
        #expect(abs(fake.samples - 1600) < 64)

        fixture.controller.settings.enabled = false
        await fixture.controller.waitForTransition()
        #expect(fixture.controller.state == .off)
        #expect(fixture.pipeline.speechTap == nil)
        #expect(!fake.isRunning)
        #expect(fixture.store.subtitles.enabled == false)
    }

    /// Распознанное доходит до кадра; выключение стирает надпись.
    @Test func transcriptReachesRenderer() async throws {
        let fixture = fixture(status: .authorized)
        fixture.controller.settings.enabled = true
        await fixture.controller.waitForTransition()
        let fake = try #require(fixture.made.value.first?.1)
        fake.emit("привет", isFinal: false)
        for _ in 0 ..< 200 where fixture.controller.lastUpdate == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.controller.lastUpdate?.text == "привет")
        #expect(fixture.renderer.isVisible(width: 1280, height: 720))
        fixture.controller.settings.enabled = false
        await fixture.controller.waitForTransition()
        #expect(!fixture.renderer.isVisible(width: 1280, height: 720))
    }

    /// Отказали — субтитры не работают, повторное включение ведёт в Системные настройки, а не в новый запрос.
    @Test func deniedPermission() async {
        let fixture = fixture(status: .denied)
        fixture.controller.settings.enabled = true
        await fixture.controller.waitForTransition()
        #expect(fixture.script.requests == 0)
        #expect(fixture.script.settingsOpened == 1)
        #expect(fixture.controller.problem?.contains("Распознавание речи") == true)
        #expect(fixture.pipeline.speechTap == nil)
        #expect(fixture.made.value.isEmpty)
    }

    /// Запуск приложения с включёнными субтитрами без разрешения: системный запрос не всплывает сам.
    @Test func launchDoesNotPrompt() async {
        let store = SettingsStore(defaults: makeTestDefaults())
        store.subtitles.enabled = true
        let fixture = fixture(status: .notDetermined, store: store)
        fixture.controller.start()
        await fixture.controller.waitForTransition()
        #expect(fixture.script.requests == 0)
        #expect(fixture.controller.problem != nil)
    }

    /// Нет языковой модели — окно пишет, что скачать.
    @Test func missingModelExplained() async {
        let fixture = fixture(status: .authorized, error: .modelMissing(.russian))
        fixture.controller.settings.enabled = true
        await fixture.controller.waitForTransition()
        #expect(fixture.controller.problem?.contains("Клавиатура → Диктовка") == true)
        #expect(fixture.pipeline.speechTap == nil)
    }

    /// Смена языка перезапускает распознаватель с новым языком.
    @Test func languageChangeRestarts() async {
        let fixture = fixture(status: .authorized)
        fixture.controller.settings.enabled = true
        await fixture.controller.waitForTransition()
        fixture.controller.settings.language = .english
        await fixture.controller.waitForTransition()
        #expect(fixture.made.value.map(\.0) == [.auto, .english])
        #expect(fixture.made.value.first?.1.isRunning == false)
        #expect(fixture.made.value.last?.1.isRunning == true)
    }

    /// Вид из настроек доходит до рендерера.
    @Test func styleReachesRenderer() {
        let fixture = fixture()
        var style = SubtitleStyle()
        style.textColor = OverlayColor(red: 1, green: 0.8, blue: 0)
        style.font = OverlayFont(name: "Menlo-Regular", bold: false)
        style.position = .top
        fixture.controller.settings.style = style
        #expect(fixture.renderer.style == style)
        #expect(fixture.store.subtitles.style == style)
    }
}

@MainActor
@Suite struct SubtitleSettingsTests {
    @Test func defaults() {
        let settings = SettingsStore(defaults: makeTestDefaults()).subtitles
        #expect(!settings.enabled)
        #expect(settings.language == .auto)
        #expect(settings.style == SubtitleStyle())
        #expect(settings.style.position == .bottom)
    }

    /// Неполные и незнакомые значения читаются с умолчаниями, остальное сохраняется.
    @Test func partialAndUnknownValues() throws {
        let defaults = makeTestDefaults()
        defaults.set(Data(#"{"enabled":true,"language":"klingon","style":{"size":0.07,"position":"left"}}"#.utf8),
                     forKey: "subtitles.settings")
        let settings = SettingsStore(defaults: defaults).subtitles
        #expect(settings.enabled)
        #expect(settings.language == .auto)
        #expect(settings.style.size == 0.07)
        #expect(settings.style.position == .bottom)
        #expect(settings.style.textColor == .white)
    }

    /// Настройки жестов 0.5 без шрифта цифр читаются: шрифт системный, цвет белый, остальное как было.
    @Test func gestureSettingsFrom05() throws {
        let defaults = makeTestDefaults()
        defaults.set(Data(#"{"enabled":true,"holdTime":0.6}"#.utf8), forKey: "gestures.settings")
        let gestures = SettingsStore(defaults: defaults).gestures
        #expect(gestures.enabled)
        #expect(gestures.holdTime == 0.6)
        #expect(gestures.reactionStyle == ReactionStyle())
    }

    /// Шрифт и цвет цифр счёта из настроек жестов доходят до рендерера реакций.
    @Test func reactionStyleReachesRenderer() {
        let store = SettingsStore(defaults: makeTestDefaults())
        let gestures = GestureController(store: store, analyzer: nil)
        let reactions = ReactionRenderer()
        gestures.onReactionStyleChange = { reactions.style = $0 }
        var style = ReactionStyle()
        style.numberColor = OverlayColor(red: 1, green: 0.3, blue: 0.3)
        style.numberFont = OverlayFont(name: "Menlo-Bold")
        gestures.settings.reactionStyle = style
        #expect(reactions.style == style)
        #expect(store.gestures.reactionStyle == style)
    }
}
