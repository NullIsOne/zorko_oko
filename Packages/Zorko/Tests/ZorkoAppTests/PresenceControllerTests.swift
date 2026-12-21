import CoreGraphics
import Foundation
import Testing
import ZorkoProcessing
import ZorkoTestSupport
import ZorkoVision
@testable import ZorkoApp

/// Конвейер для тестов: запоминает, что ему отдано вместо живого кадра.
final class FakeAwayTarget: AwayTarget {
    private(set) var calls: [PlaceholderMedia?] = []

    var isAway: Bool { calls.last.map { $0 != nil } ?? false }

    func setAway(_ media: PlaceholderMedia?) {
        calls.append(media)
    }
}

/// «Скоро вернусь»: переходы, гистерезис, ручной режим. Время подставное, распознавание подаётся рукой.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PresenceControllerTests {
    let time = Box<TimeInterval>(1000)
    let target = FakeAwayTarget()
    let store = SettingsStore(defaults: makeTestDefaults())
    let placeholders: PlaceholderController
    let presence: PresenceController

    init() {
        var settings = PlaceholderSettings()
        settings.autoAway = true
        settings.awayDelay = 10
        store.placeholders = settings
        let time = self.time
        placeholders = PlaceholderController(store: store, target: FakePlaceholderTarget(),
                                             directory: FileManager.default.temporaryDirectory)
        presence = PresenceController(target: target, placeholders: placeholders, detector: nil) { time.value }
    }

    /// Распознавания каждые 0,2 с на отрезке `seconds`.
    func observe(present: Bool, for seconds: TimeInterval) {
        let steps = Int((seconds / 0.2).rounded())
        for _ in 0 ..< steps {
            time.value += 0.2
            presence.observe(.init(present: present, box: present ? CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.6) : nil,
                                   time: time.value))
        }
    }

    /// Никого 10 с — «ушёл» и заглушка «Скоро вернусь»; уверенно в кадре 1 с — «вернулся».
    @Test func awayAfterDelayBackAfterOneSecond() {
        observe(present: true, for: 2)
        observe(present: false, for: 9.8)
        #expect(presence.state == .here)
        #expect(presence.secondsToTransition.map { abs($0 - 0.2) < 0.01 } == true)
        observe(present: false, for: 0.2)
        #expect(presence.state == .away(.automatic))
        #expect(target.isAway)
        #expect(target.calls.last??.card.title == "Скоро вернусь")
        // Присутствие считается от первого распознавания «есть»: 5 распознаваний — 0,8 с, мало.
        observe(present: true, for: 1)
        #expect(presence.state == .away(.automatic))
        observe(present: true, for: 0.2)
        #expect(presence.state == .here)
        #expect(!target.isAway)
    }

    /// Гистерезис: наклон или поворот (Vision не видит человека пару секунд) не уводят; одиночное «есть»
    /// во время отсутствия не возвращает.
    @Test func hysteresis() {
        for _ in 0 ..< 5 {
            observe(present: false, for: 3)
            observe(present: true, for: 0.4)
        }
        #expect(presence.state == .here)
        observe(present: false, for: 10)
        #expect(presence.state == .away(.automatic))
        for _ in 0 ..< 5 {
            observe(present: true, for: 0.6)
            observe(present: false, for: 0.2)
        }
        #expect(presence.state == .away(.automatic))
    }

    /// Ручной режим: автоматика его не перебивает, пока человек сидит; ушёл и вернулся — «здесь».
    @Test func manualHoldsUntilReturn() {
        observe(present: true, for: 1)
        presence.toggleManual()
        #expect(presence.state == .away(.manual))
        #expect(target.isAway)
        observe(present: true, for: 5)
        #expect(presence.state == .away(.manual))
        observe(present: false, for: 3)
        observe(present: true, for: 1.2)
        #expect(presence.state == .here)
    }

    /// «Я здесь» снимает и автоматический уход; автоматика заново ждёт полную задержку.
    @Test func manualReturnRearmsAutomation() {
        observe(present: false, for: 10)
        #expect(presence.state == .away(.automatic))
        presence.toggleManual()
        #expect(presence.state == .here)
        observe(present: false, for: 9.8)
        #expect(presence.state == .here)
        observe(present: false, for: 0.2)
        #expect(presence.state == .away(.automatic))
    }

    /// Без автоматики уводит только кнопка; выключили автоматику во время ухода — «здесь».
    @Test func automationOff() {
        observe(present: false, for: 10)
        #expect(presence.state == .away(.automatic))
        placeholders.settings.autoAway = false
        presence.settingsChanged()
        #expect(presence.state == .here)
        observe(present: false, for: 30)
        #expect(presence.state == .here)
        presence.toggleManual()
        #expect(presence.state == .away(.manual))
    }

    /// Задержка настраивается; включение автоматики отсчитывает её с этого момента.
    @Test func delayFromSettings() {
        placeholders.settings.autoAway = false
        presence.settingsChanged()
        observe(present: false, for: 20)
        placeholders.settings.awayDelay = 5
        placeholders.settings.autoAway = true
        presence.settingsChanged()
        observe(present: false, for: 4.8)
        #expect(presence.state == .here)
        observe(present: false, for: 0.2)
        #expect(presence.state == .away(.automatic))
    }
}
