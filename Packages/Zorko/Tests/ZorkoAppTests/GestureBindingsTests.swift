import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoGestures
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Смена источника и эффекта, «Я отошёл» — фейки вместо `SourceManager`, `EffectsController`, `PresenceController`.
@MainActor
final class FakeGestureTargets: SourceSwitching, EffectSwitching, AwayToggling {
    var switches: [Int] = []
    var effects = 0
    var away = 0

    func switchSource(by step: Int) {
        switches.append(step)
    }

    func nextEffect() {
        effects += 1
    }

    func toggleManual() {
        away += 1
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct GestureBindingsTests {
    let point = CGPoint(x: 0.4, y: 0.5)

    func event(_ gesture: Gesture, count: Int? = nil) -> GestureEvent {
        GestureEvent(candidate: GestureCandidate(gesture: gesture, count: count, position: point), time: 0)
    }

    /// По умолчанию все жесты включены и дают свою анимацию, свайпы переключают камеры; выключенный жест
    /// не попадает в распознаватель.
    @Test func defaults() {
        let bindings = GestureBindings()
        for gesture in [Gesture.thumbsUp, .victory, .heart, .count, .burger, .palmItem, .clap] {
            #expect(bindings[gesture] == GestureBinding(enabled: true, action: .ownAnimation))
        }
        // Хлопок по умолчанию — салют в точке хлопка.
        let clap = GestureCandidate(gesture: .clap, position: CGPoint(x: 0.5, y: 0.6))
        #expect(GestureAction.ownReaction(for: clap) == .fireworks)
        #expect(GestureAction.fireworks.reaction(for: clap) == .fireworks)
        #expect(bindings[.swipeLeft] == GestureBinding(enabled: true, action: .previousCamera))
        #expect(bindings[.swipeRight] == GestureBinding(enabled: true, action: .nextCamera))
        #expect(GestureAction.ownReaction(for: event(.swipeRight).candidate) == .swipe(leftInFrame: true))
        var settings = GestureSettings()
        #expect(settings.configuration.enabled == Set(Gesture.allCases))
        settings.bindings[.victory].enabled = false
        #expect(settings.configuration.enabled == Set(Gesture.allCases).subtracting([.victory]))
        #expect(GestureAction.ownReaction(for: event(.victory).candidate) == .confetti)
        #expect(GestureAction.ownReaction(for: event(.heart).candidate) == .hearts)
        #expect(GestureAction.ownReaction(for: event(.count, count: 4).candidate) == .number(4))
    }

    /// Настройки 0.5 без связок читаются с умолчаниями; связки сохраняются и читаются; незнакомое действие
    /// (настройки более новой версии) — своя анимация.
    @Test func migrationAndRoundTrip() throws {
        let old = try JSONDecoder().decode(GestureSettings.self, from: Data(#"{"enabled": true, "holdTime": 0.6}"#.utf8))
        #expect(old.enabled)
        #expect(old.holdTime == 0.6)
        #expect(old.bindings == GestureBindings())

        var settings = GestureSettings()
        settings.bindings[.heart] = GestureBinding(enabled: false, action: .nextCamera)
        settings.bindings[.thumbsUp].action = .away
        let store = SettingsStore(defaults: makeTestDefaults())
        store.gestures = settings
        #expect(store.gestures == settings)

        let future = #"{"bindings": {"victory": {"enabled": true, "action": "slides"}, "heart": {}}}"#
        let decoded = try JSONDecoder().decode(GestureSettings.self, from: Data(future.utf8))
        #expect(decoded.bindings[.victory] == GestureBinding(enabled: true, action: .ownAnimation))
        #expect(decoded.bindings[.heart] == GestureBinding())

        // Действие счёта из сборки, где его можно было выбрать, не читается: счёт всегда показывает цифру.
        let oldCount = #"{"bindings": {"count": {"enabled": false, "action": "nextEffect"}}}"#
        let count = try JSONDecoder().decode(GestureSettings.self, from: Data(oldCount.utf8))
        #expect(count.bindings[.count] == GestureBinding(enabled: false, action: .ownAnimation))
        #expect(!GestureBindings.choosesAction(.count))
        #expect(Gesture.allCases.filter(GestureBindings.choosesAction)
            == [.thumbsUp, .victory, .heart, .swipeLeft, .swipeRight, .burger, .palmItem, .clap])
    }

    /// Действия по связкам: анимации (своя и чужая), смена камеры, эффект, «Я отошёл», ничего. Счёт всегда
    /// показывает цифру, даже если ему пытались назначить действие.
    @Test func actionsFollowBindings() {
        let reactions = FakeReactions()
        let targets = FakeGestureTargets()
        var bindings = GestureBindings()
        bindings[.thumbsUp].action = .hearts
        bindings[.victory].action = .nextCamera
        bindings[.heart].action = .nextEffect
        bindings[.count].action = .nextEffect
        #expect(bindings[.count].action == .ownAnimation)
        let actions = GestureActions(reactions: reactions, bindings: { bindings }, sources: targets, effects: targets,
                                     presence: targets)
        actions.perform(event(.thumbsUp))
        actions.perform(event(.victory))
        actions.perform(event(.heart))
        actions.perform(event(.count, count: 3))
        #expect(reactions.triggered.map(\.0) == [.hearts, .number(3)])
        #expect(reactions.triggered.first?.1 == point)
        #expect(targets.switches == [1])
        #expect(targets.effects == 1)

        bindings[.thumbsUp].action = .away
        bindings[.victory].action = .previousCamera
        bindings[.heart].action = .nothing
        actions.perform(event(.thumbsUp))
        actions.perform(event(.victory))
        actions.perform(event(.heart))
        #expect(targets.away == 1)
        #expect(targets.switches == [1, -1])
        #expect(reactions.triggered.count == 2)
    }

    /// Окно «Эффекты»: переключатель и действие жеста сохраняются в настройках и доходят до распознавателя.
    @Test func viewModelEditsBindings() {
        let fixture = GesturesFixture()
        let viewModel = GesturesViewModel(gestures: fixture.gestures, effects: fixture.effects.effects,
                                          output: OutputController(pipeline: FramePipeline(sink: FakeFrameSink()),
                                                                   settings: fixture.effects.store))
        #expect(viewModel.gesturesInOrder == [.thumbsUp, .victory, .heart, .count, .swipeLeft, .swipeRight, .burger,
                                              .palmItem, .clap])
        #expect(GesturesViewModel.title(of: .count) == "1–10 Счёт на пальцах")
        viewModel.setEnabled(false, for: .victory)
        viewModel.setAction(.nextCamera, for: .heart)
        #expect(viewModel.binding(for: .victory).enabled == false)
        #expect(fixture.effects.store.gestures.bindings[.heart].action == .nextCamera)
        // ✌️ выключен — два пальца считаются «2».
        fixture.gestures.settings.enabled = true
        var labels: [String] = []
        fixture.gestures.onEvent = { labels.append($0.candidate.label) }
        fixture.feed([SyntheticHands.victory(depth: 0.7)], seconds: 1)
        #expect(labels == ["2"])
        // При вебке — подсказка, что руки видит Kinect.
        fixture.effects.effects.sourceChanged(hasDepth: false, isInfrared: false)
        #expect(viewModel.hint == GesturesViewModel.webcamHint)
    }

    /// Следующий эффект — фон по кругу.
    @Test func nextEffectCycles() {
        let fixture = EffectsFixture()
        var seen: [EffectSettings.Background] = []
        for _ in EffectSettings.Background.allCases {
            fixture.effects.nextEffect()
            seen.append(fixture.effects.settings.background)
        }
        #expect(seen == [.blur, .replace, .remove, .off])
    }

    /// «Я отошёл» жестом — ручной режим: автоматика его не снимает, повторный жест возвращает. Жест во время
    /// автоматического «ушёл» возвращает, и автоматика снова ждёт полную задержку.
    @Test func awayByGestureKeepsPresenceRules() {
        let time = Box<TimeInterval>(1000)
        let store = SettingsStore(defaults: makeTestDefaults())
        var placeholderSettings = PlaceholderSettings()
        placeholderSettings.autoAway = true
        placeholderSettings.awayDelay = 10
        store.placeholders = placeholderSettings
        let placeholders = PlaceholderController(store: store, target: FakePlaceholderTarget(),
                                                 directory: FileManager.default.temporaryDirectory)
        let presence = PresenceController(target: FakeAwayTarget(), placeholders: placeholders, detector: nil) { time.value }
        func observe(present: Bool, for seconds: TimeInterval) {
            for _ in 0 ..< Int((seconds / 0.2).rounded()) {
                time.value += 0.2
                presence.observe(.init(present: present, box: nil, time: time.value))
            }
        }
        var bindings = GestureBindings()
        bindings[.thumbsUp].action = .away
        let actions = GestureActions(reactions: FakeReactions(), bindings: { bindings }, presence: presence)

        observe(present: true, for: 1)
        actions.perform(event(.thumbsUp))
        #expect(presence.state == .away(.manual))
        observe(present: true, for: 5)
        #expect(presence.state == .away(.manual))
        actions.perform(event(.thumbsUp))
        #expect(presence.state == .here)

        observe(present: false, for: 10.2)
        #expect(presence.state == .away(.automatic))
        actions.perform(event(.thumbsUp))
        #expect(presence.state == .here)
        observe(present: false, for: 9)
        #expect(presence.state == .here)
        observe(present: false, for: 1.2)
        #expect(presence.state == .away(.automatic))
    }
}
