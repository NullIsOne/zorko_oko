import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoGestures
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

@MainActor
final class GesturesFixture {
    let effects = EffectsFixture()
    lazy var gestures: GestureController = {
        let gestures = GestureController(store: effects.store, analyzer: nil)
        effects.effects.gesturesNeedHands = gestures.needsHands
        gestures.onNeedsHandsChange = { [weak self] in self?.effects.effects.gesturesNeedHands = $0 }
        return gestures
    }()

    /// Поза `seconds` секунд с 15 Гц: рука на 30 см ближе тела.
    func feed(_ hands: [HandPose], seconds: Double, start: Double = 0) {
        let body = SyntheticHands.body(depth: 1.0)
        for index in 0 ..< Int((seconds * 15).rounded()) {
            gestures.observe(HandsObservation(time: start + Double(index) / 15, hands: hands, body: body, aspect: 4.0 / 3))
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct GestureControllerTests {
    /// По умолчанию жесты выключены; настройки прошлых версий (без жестов или без новых полей) читаются
    /// с умолчаниями.
    @Test func settingsDefaultsAndMigration() throws {
        #expect(GestureSettings() == GestureSettings())
        #expect(!GestureSettings().enabled)
        #expect(GestureSettings().holdTime == 0.4)
        let old = try JSONDecoder().decode(GestureSettings.self, from: Data(#"{"enabled": true}"#.utf8))
        #expect(old.enabled)
        #expect(old.holdTime == 0.4)
        let store = SettingsStore(defaults: makeTestDefaults())
        #expect(store.gestures == GestureSettings())
        var settings = GestureSettings()
        settings.holdTime = 5
        #expect(settings.configuration.holdTime == GestureSettings.holdTimeRange.upperBound)
    }

    /// Руки от Vision и глубина Kinect — только пока жесты включены и источник Kinect.
    @Test func handsOnlyWhenEnabledOnKinect() {
        let fixture = GesturesFixture()
        let gestures = fixture.gestures
        let effects = fixture.effects
        effects.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(!effects.target.effectsConfiguration.requirements.contains(.hands))
        #expect(!effects.kinect.depthEnabled)
        gestures.settings.enabled = true
        #expect(effects.target.effectsConfiguration.requirements == [.hands])
        #expect(effects.kinect.depthEnabled)
        #expect(effects.store.gestures.enabled)
        // Вебка: жесты в 0.5 только с Kinect.
        effects.effects.sourceChanged(hasDepth: false, isInfrared: false)
        #expect(effects.target.effectsConfiguration.requirements.isEmpty)
        effects.effects.sourceChanged(hasDepth: true, isInfrared: false)
        gestures.settings.enabled = false
        #expect(effects.target.effectsConfiguration.requirements.isEmpty)
        #expect(!effects.kinect.depthEnabled)
    }

    /// Сработавший жест уходит в `onEvent` и счётчик; отказ — в счётчик с причиной; выключено — ничего.
    @Test func eventsAndTallies() {
        let fixture = GesturesFixture()
        let gestures = fixture.gestures
        var events: [String] = []
        gestures.onEvent = { events.append($0.candidate.label) }
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 1)
        #expect(events.isEmpty)
        #expect(gestures.lastStep == nil)

        gestures.settings.enabled = true
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 1)
        fixture.feed([SyntheticHands.victory(depth: 0.95)], seconds: 1, start: 1)
        fixture.feed([], seconds: 0.5, start: 2)
        #expect(events == ["👍"])
        #expect(gestures.tallies["👍"]?.fired == 1)
        #expect(gestures.tallies["✌️"]?.rejected == [.outOfZone(.notForward): 1])
        #expect(gestures.lastStep?.hands.isEmpty == true)

        gestures.resetTallies()
        #expect(gestures.tallies.isEmpty)
        gestures.settings.enabled = false
        #expect(gestures.lastStep == nil)
    }

    /// Время удержания из настроек доходит до распознавателя.
    @Test func holdTimeFromSettings() {
        let fixture = GesturesFixture()
        let gestures = fixture.gestures
        var events: [String] = []
        gestures.onEvent = { events.append($0.candidate.label) }
        gestures.settings.enabled = true
        gestures.settings.holdTime = 1
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 0.8)
        #expect(events.isEmpty)
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 0.4, start: 0.8)
        #expect(events == ["👍"])
    }

    /// Строки «Скелета»: поза, пальцы, удержание, причина, глубина тела; подпись руки.
    @Test func skeletonLabels() {
        var recognizer = GestureRecognizer()
        let body = SyntheticHands.body(depth: 1.0)
        let step = recognizer.process(HandsObservation(time: 0, hands: [SyntheticHands.victory(depth: 0.7)], body: body,
                                                       aspect: 4.0 / 3))
        #expect(GesturesViewModel.status(step, holdTime: 0.3) == "поза ✌️ · пальцев 2 · 0.00/0.30 с · не удержан · тело 100 см")
        #expect(GesturesViewModel.label(for: step.hands[0]) == "✌️ 2 · 90% · 70 см (−30)")
        let outside = recognizer.process(HandsObservation(time: 1, hands: [SyntheticHands.palm(depth: 0.95)], body: body,
                                                          aspect: 4.0 / 3))
        #expect(GesturesViewModel.status(outside, holdTime: 0.3)
            == "поза 5 · пальцев 5 · вне зоны: рука не вынесена вперёд · тело 100 см")
        var fresh = GestureRecognizer()
        var clap = fresh.process(HandsObservation(time: 0, hands: [], body: nil, aspect: 4.0 / 3))
        clap.clapBlock = GestureBlock.noClapSound
        #expect(GesturesViewModel.status(clap, holdTime: 0.3) == "рук нет · 👏 нет звука хлопка")
    }

    /// Пики звука прикладываются к наблюдениям, только пока микрофон работает, старые забываются, и всё это
    /// попадает в запись жестов.
    @Test func soundOnsetsForClap() throws {
        let effects = EffectsFixture()
        let microphone = Box(true)
        let gestures = GestureController(store: effects.store, analyzer: nil) { microphone.value }
        gestures.settings.enabled = true
        gestures.startRecording()
        let body = SyntheticHands.body(depth: 1.0)
        gestures.noteSoundOnset(0.05)
        gestures.observe(HandsObservation(time: 0.1, hands: [], body: body, aspect: 4.0 / 3))
        gestures.noteSoundOnset(3)
        gestures.observe(HandsObservation(time: 3.1, hands: [], body: body, aspect: 4.0 / 3))
        microphone.value = false
        gestures.observe(HandsObservation(time: 3.2, hands: [], body: body, aspect: 4.0 / 3))
        let recording = try #require(gestures.stopRecording())
        #expect(recording.frames.map(\.observation.sound) == [SoundCue(onsets: [0.05]), SoundCue(onsets: [3]), nil])
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct GestureRecordingTests {
    /// Запись идёт, пока её не остановят; сохраняется в выбранную папку только числами (JSON).
    @Test func recordAndSave() throws {
        let fixture = GesturesFixture()
        let gestures = fixture.gestures
        let viewModel = GesturesViewModel(gestures: gestures, effects: fixture.effects.effects,
                                          output: OutputController(pipeline: FramePipeline(sink: FakeFrameSink()),
                                                                   settings: fixture.effects.store))
        fixture.effects.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(viewModel.hint == nil)
        #expect(!viewModel.canRecord)
        viewModel.enabled = true
        #expect(viewModel.canRecord)
        viewModel.startRecording()
        #expect(viewModel.isRecording)
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 1)
        #expect(viewModel.recordingStatus == "Запись 0:00")
        viewModel.stopRecording()
        #expect(!viewModel.isRecording)
        let recording = try #require(viewModel.pendingRecording)
        #expect(recording.frames.count == 15)
        #expect(recording.frames.flatMap(\.decision.events).map(\.candidate.label) == ["👍"])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-gestures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        viewModel.savePendingRecording(to: folder)
        #expect(viewModel.pendingRecording == nil)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        #expect(files.first?.lastPathComponent.hasPrefix("gestures-") == true)
        let saved = try GestureRecording.decode(try Data(contentsOf: try #require(files.first)))
        #expect(saved.frames.count == 15)
    }
}

final class FakeReactions: ReactionTarget {
    var triggered: [(ReactionKind, CGPoint?)] = []
    var mirrored: [Bool] = []
    /// Что держится в кадре сейчас (nil — ничего) и сколько раз прятали.
    var sticker: (sticker: Sticker, position: CGPoint?, size: Double)?
    var hides = 0
    var crushes = 0

    func trigger(_ kind: ReactionKind, at position: CGPoint?, mirrored: Bool) {
        triggered.append((kind, position))
        self.mirrored.append(mirrored)
    }

    func showSticker(_ sticker: Sticker, at position: CGPoint?, size: Double) {
        self.sticker = (sticker, position, size)
    }

    func hideSticker() {
        sticker = nil
        hides += 1
    }

    func crushSticker() {
        sticker = nil
        crushes += 1
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct GestureActionsTests {
    /// У каждого жеста своя анимация у руки: 👍, ладонь — цифра «5».
    @Test func ownAnimations() {
        let reactions = FakeReactions()
        let actions = GestureActions(reactions: reactions)
        let fixture = GesturesFixture()
        fixture.gestures.onEvent = { actions.perform($0) }
        fixture.gestures.settings.enabled = true
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 0.6)
        fixture.feed([SyntheticHands.palm(depth: 0.7)], seconds: 1, start: 0.6)
        #expect(reactions.triggered.map(\.0) == [.thumbsUp, .number(5)])
        #expect(reactions.triggered.allSatisfy { $0.1 != nil })
        let point = CGPoint(x: 0.5, y: 0.5)
        // В звонке не Kinect — реакция снизу по центру.
        actions.usesFixedPosition = true
        actions.perform(GestureEvent(candidate: GestureCandidate(gesture: .thumbsUp, position: point), time: 0))
        #expect(reactions.triggered.last?.1 == nil)
    }

    /// Действие «Мьют / анмьют» переключает мьют микрофона; по умолчанию ни на один жест не назначено.
    @Test func muteAction() {
        #expect(Gesture.allCases.allSatisfy { GestureBindings()[$0].action != .mute })
        #expect(GestureAction.allCases.contains(.mute))
        #expect(GestureAction.mute.title == "Микрофон: выключить / включить")
        let microphone = FakeMicrophone()
        var bindings = GestureBindings()
        bindings[.thumbsUp] = GestureBinding(action: .mute)
        let reactions = FakeReactions()
        let actions = GestureActions(reactions: reactions, bindings: { bindings }, microphone: microphone)
        let event = GestureEvent(candidate: GestureCandidate(gesture: .thumbsUp, position: CGPoint(x: 0.5, y: 0.5)), time: 0)
        actions.perform(event)
        #expect(microphone.toggles == 1)
        actions.perform(event)
        #expect(microphone.toggles == 2)
        #expect(reactions.triggered.isEmpty)
    }

    /// Эмодзи 👍 нарисован пальцами вправо от запястья: 👍 пальцами влево рисуется отражённым, вправо — как есть.
    @Test func thumbsUpFollowsHand() {
        let reactions = FakeReactions()
        let actions = GestureActions(reactions: reactions)
        let fixture = GesturesFixture()
        fixture.gestures.onEvent = { actions.perform($0) }
        fixture.gestures.settings.enabled = true
        fixture.feed([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 0.6)
        fixture.feed([], seconds: 0.5, start: 0.6)
        fixture.feed([SyntheticHands.thumbsUp(mirrored: true, depth: 0.7)], seconds: 0.6, start: 3.2)
        #expect(reactions.triggered.map(\.0) == [.thumbsUp, .thumbsUp])
        #expect(reactions.mirrored == [true, false])
    }
}

/// Микрофон для действия «Мьют / анмьют».
@MainActor
final class FakeMicrophone: MicrophoneMuting {
    private(set) var toggles = 0

    func toggleMute() {
        toggles += 1
    }
}
