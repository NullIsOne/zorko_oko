import CoreGraphics
import Foundation
import Testing
@testable import ZorkoProcessing

/// «Буквы изо рта» без рисования: время подставное, траектории и бюджет — на числах.
@Suite(.timeLimit(.minutes(1))) struct LetterFlightsTests {
    static let mouth = CGPoint(x: 0.5, y: 0.6)

    static func word(_ index: Int, _ text: String, offset: Int = 0) -> PlacedWord {
        PlacedWord(index: index, text: text, offset: offset)
    }

    /// Доля пути летящей буквы; не летит — nil.
    static func progress(_ state: LetterFlights.LetterState) -> Double? {
        if case let .flying(progress) = state {
            return progress
        }
        return nil
    }

    static func near(_ state: LetterFlights.LetterState, _ expected: Double) -> Bool {
        progress(state).map { abs($0 - expected) < 1e-9 } ?? false
    }

    /// Буквы вылетают по одной через 0,04 с, каждая летит 0,4 с; длинное слово целиком на месте за 0,6 с.
    @Test func lettersFlyOneByOne() {
        var flights = LetterFlights()
        flights.update(words: [Self.word(0, "мир")], mouth: Self.mouth, enabled: true, now: 10)
        #expect(flights.stats.launched == 1)
        #expect(flights.mouth(of: 0) == Self.mouth)
        #expect(flights.state(of: 0, letter: 0, now: 10) == .flying(0))
        #expect(flights.state(of: 0, letter: 2, now: 10) == .waiting)
        #expect(Self.near(flights.state(of: 0, letter: 0, now: 10.2), 0.5))
        #expect(Self.near(flights.state(of: 0, letter: 2, now: 10.4), 0.8))
        #expect(flights.state(of: 0, letter: 0, now: 10.4) == .landed)
        #expect(flights.flyingLetters(now: 10) == 3)
        #expect(flights.flyingLetters(now: 10.49) == 0)

        var long = LetterFlights()
        long.update(words: [Self.word(5, "достопримечательность")], mouth: Self.mouth, enabled: true, now: 0)
        #expect(long.flyingLetters(now: 0.599) == 1)
        #expect(long.flyingLetters(now: 0.601) == 0)
        // Приземлившееся слово забывается на следующем кадре и больше не летит.
        long.update(words: [Self.word(5, "достопримечательность")], mouth: Self.mouth, enabled: true, now: 0.7)
        #expect(!long.isFlying(5))
    }

    /// Дуга: от рта к месту в строке, посередине выше обоих; буква растёт и при посадке встаёт в размер строки.
    @Test func trajectory() {
        let start = CGPoint(x: 640, y: 400), target = CGPoint(x: 300, y: 80)
        #expect(LetterFlights.point(progress: 0, from: start, to: target, arc: 86) == start)
        #expect(LetterFlights.point(progress: 1, from: start, to: target, arc: 86) == target)
        let middle = LetterFlights.point(progress: 0.5, from: start, to: target, arc: 86)
        #expect(middle.y > (start.y + target.y) / 2)
        #expect(middle.x < start.x && middle.x > target.x)
        // Сначала поднимается над ртом, потом падает.
        #expect(LetterFlights.point(progress: 0.15, from: start, to: target, arc: 86).y > start.y)
        #expect(abs(LetterFlights.scale(progress: 0) - 0.4) < 1e-9)
        #expect(LetterFlights.scale(progress: 0.9) > 1)
        #expect(abs(LetterFlights.scale(progress: 1) - 1) < 1e-9)
        #expect(LetterFlights.opacity(progress: 0) == 0)
        #expect(LetterFlights.opacity(progress: 0.5) == 1)
        #expect(LetterFlights.jitter(index: 3, letter: 1) == LetterFlights.jitter(index: 3, letter: 1))
        #expect((0 ..< 50).allSatisfy { abs(LetterFlights.jitter(index: $0, letter: 2)) <= 1 })
    }

    /// Лица нет — слово сразу в строке; появилось лицо — летят только следующие слова.
    @Test func noFaceGoesStraightToLine() {
        var flights = LetterFlights()
        flights.update(words: [Self.word(0, "привет")], mouth: nil, enabled: true, now: 0)
        #expect(!flights.isFlying(0))
        #expect(flights.state(of: 0, letter: 0, now: 0) == .landed)
        #expect(flights.stats.noFace == 1)
        flights.update(words: [Self.word(0, "привет"), Self.word(1, "мир", offset: 7)], mouth: Self.mouth,
                       enabled: true, now: 0.1)
        #expect(!flights.isFlying(0))
        #expect(flights.isFlying(1))
    }

    /// Выключено — без анимации и без счётчиков.
    @Test func disabledDoesNotAnimate() {
        var flights = LetterFlights()
        flights.update(words: [Self.word(0, "привет")], mouth: Self.mouth, enabled: false, now: 0)
        #expect(!flights.isFlying(0))
        #expect(flights.flyingLetters(now: 0) == 0)
        #expect(flights.stats == LetterFlights.Stats())
    }

    /// Правка промежуточного варианта: старое слово не летит заново, а летящее поправленное слово летит дальше
    /// с новым текстом (сборка 24.12 09:46 его сбрасывала — «вы» → «выноси» вставало в строку без полёта).
    @Test func revisionKeepsFlight() {
        var flights = LetterFlights()
        flights.update(words: [Self.word(0, "вы")], mouth: Self.mouth, enabled: true, now: 0)
        let outcomes = flights.update(words: [Self.word(0, "выноси")], mouth: Self.mouth, enabled: true, now: 0.1)
        #expect(outcomes.isEmpty)
        #expect(flights.isFlying(0))
        #expect(flights.stats.launched == 1)
        // Новые буквы вылетают вслед за старыми: 6-я — через 0,2 с после первой.
        #expect(flights.state(of: 0, letter: 5, now: 0.1) == .waiting)
        #expect(Self.near(flights.state(of: 0, letter: 5, now: 0.3), 0.25))
        #expect(flights.flyingLetters(now: 0.1) == 6)

        // Приземлившееся слово, поправленное потом, заново не летит.
        flights.update(words: [Self.word(0, "выноси")], mouth: Self.mouth, enabled: true, now: 1)
        flights.update(words: [Self.word(0, "выносим")], mouth: Self.mouth, enabled: true, now: 1.1)
        #expect(!flights.isFlying(0))
        #expect(flights.stats.launched == 1)
    }

    /// Каждое новое слово — полёт или причина без полёта; последняя причина и число слов без полёта — для отладки.
    @Test func outcomesExplainSkips() {
        var flights = LetterFlights()
        let first = flights.update(words: [Self.word(0, "раз")], mouth: nil, enabled: true, now: 0)
        #expect(first.map(\.outcome) == [.noFace])
        let second = flights.update(words: [Self.word(0, "раз"), Self.word(1, "два", offset: 4)], mouth: Self.mouth,
                                    enabled: true, now: 0.1)
        #expect(second.map(\.index) == [1])
        #expect(second.map(\.outcome) == [.launched])
        #expect(flights.stats.skipped == 1)
        #expect(flights.stats.lastSkip == .noFace)
        let off = flights.update(words: [Self.word(2, "три")], mouth: Self.mouth, enabled: false, now: 0.2)
        #expect(off.map(\.outcome) == [.disabled])
        #expect(flights.stats.skipped == 1)
    }

    /// Слова одного кадра вылетают друг за другом.
    @Test func batchLaunchesInTurn() {
        var flights = LetterFlights()
        flights.update(words: [Self.word(0, "раз"), Self.word(1, "два", offset: 4)], mouth: Self.mouth, enabled: true,
                       now: 0)
        #expect(flights.state(of: 1, letter: 0, now: 0.1) == .waiting)
        #expect(flights.state(of: 1, letter: 0, now: 0.12) == .flying(0))
    }

    /// Быстрая речь: новое слово каждые 2 кадра (15 слов в секунду), кадры 30 к/с — в полёте никогда не больше `maxLetters` букв,
    /// лишние слова встают в строку без полёта. 20 слов в одном кадре — тоже не больше лимита.
    @Test func budgetUnderFastSpeech() {
        var flights = LetterFlights()
        let limit = flights.configuration.maxLetters
        var words: [PlacedWord] = []
        var worst = 0
        for frame in 0 ..< 150 {
            let now = Double(frame) / 30
            if frame % 2 == 0 {
                words.append(Self.word(frame / 2, "слово\(frame / 2 % 10)"))
                words = Array(words.suffix(8))
            }
            flights.update(words: words, mouth: Self.mouth, enabled: true, now: now)
            worst = max(worst, flights.flyingLetters(now: now))
        }
        #expect(worst <= limit)
        #expect(worst > limit / 2)
        #expect(flights.stats.launched + flights.stats.overBudget == 75)
        #expect(flights.stats.overBudget > 0)

        var burst = LetterFlights()
        burst.update(words: (0 ..< 20).map { Self.word($0, "буквы") }, mouth: Self.mouth, enabled: true, now: 0)
        #expect(burst.flyingLetters(now: 0) <= limit)
        #expect(burst.stats.launched == limit / 5)
        #expect(burst.stats.overBudget == 20 - limit / 5)
    }
}
