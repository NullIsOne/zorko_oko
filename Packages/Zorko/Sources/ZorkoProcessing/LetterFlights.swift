import CoreGraphics
import Foundation

/// «Буквы изо рта»: новое слово субтитров вылетает изо рта по букве и по дуге падает на своё место в строке.
/// Чистая логика без рисования и часов: какие слова летят, где каждая буква в момент `now`, сколько букв в полёте.
///
/// Новое слово — со сквозным номером больше всех виденных (`PlacedWord.index`): правка промежуточного варианта
/// старых слов не запускает их заново, а летящее слово, которое распознаватель поправил («вы» → «выноси»),
/// летит дальше с новым текстом. Рта нет (нет лица в кадре) или выключено — слово сразу в строке.
/// Букв в полёте не больше `maxLetters`: при быстрой речи лишние слова встают в строку без полёта.
public struct LetterFlights: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// Полёт одной буквы, с.
        public var flight: TimeInterval = 0.4
        /// Пауза между вылетом соседних букв, с…
        public var letterGap: TimeInterval = 0.04
        /// …но все буквы слова вылетают за это время, с: слово целиком на месте за 0,4–0,6 с.
        public var maxStagger: TimeInterval = 0.2
        /// Слова, появившиеся в одном кадре, вылетают друг за другом через столько, с.
        public var wordGap: TimeInterval = 0.12
        /// Больше букв одновременно в полёте не бывает (бюджет кадра).
        public var maxLetters = 40
        /// Насколько дуга поднимается над ртом и строкой — доля высоты кадра.
        public var arc = 0.12
        /// Разброс места вылета — доля высоты кадра.
        public var spread = 0.03

        public init() {}
    }

    /// Что стало с новым словом.
    public enum Outcome: String, Sendable, Equatable {
        case launched = "полёт"
        case noFace = "нет лица"
        case overBudget = "сверх лимита букв"
        case disabled = "выключено"
    }

    /// Счётчики для отладки.
    public struct Stats: Sendable, Equatable {
        /// Слов вылетело изо рта.
        public var launched = 0
        /// Слов сразу в строку: лица в кадре не было.
        public var noFace = 0
        /// Слов сразу в строку: в полёте и так `maxLetters` букв.
        public var overBudget = 0
        /// Почему последнее слово без полёта встало сразу в строку (кроме «выключено»).
        public var lastSkip: Outcome?

        public init() {}

        /// Слов без полёта при включённых буквах.
        public var skipped: Int { noFace + overBudget }
    }

    /// Где буква слова сейчас.
    public enum LetterState: Sendable, Equatable {
        /// Ещё не вылетела: в строке её нет.
        case waiting
        /// Летит: доля пути 0…1.
        case flying(Double)
        /// На месте в строке.
        case landed
    }

    public let configuration: Configuration
    public private(set) var stats = Stats()

    private var flights: [Int: Flight] = [:]
    private var seenThrough = Int.min

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Кадр: слова строк сейчас и рот в долях кадра выхода (y снизу); nil — лица нет. Новые слова вылетают,
    /// забытые — перестают лететь, поправленные — летят дальше с новым текстом. `enabled == false` — всё сразу
    /// в строке. Возвращает, что стало с каждым новым словом (для журнала).
    @discardableResult
    public mutating func update(words: [PlacedWord], mouth: CGPoint?, enabled: Bool,
                                now: TimeInterval) -> [(index: Int, outcome: Outcome)] {
        let current = Dictionary(words.map { ($0.index, $0.text) }) { first, _ in first }
        flights = flights.compactMapValues { flight in
            guard let text = current[flight.index] else {
                return nil
            }
            var updated = flight
            updated.text = text
            return isLanded(updated, now: now) ? nil : updated
        }
        var inFlight = flyingLetters(now: now)
        var batch = 0
        var outcomes: [(index: Int, outcome: Outcome)] = []
        for word in words.sorted(by: { $0.index < $1.index }) where word.index > seenThrough {
            seenThrough = word.index
            let outcome: Outcome
            if !enabled {
                outcome = .disabled
            } else if let mouth {
                let letters = word.text.count
                if inFlight + letters <= configuration.maxLetters {
                    flights[word.index] = Flight(index: word.index, text: word.text,
                                                 start: now + Double(batch) * configuration.wordGap, mouth: mouth)
                    inFlight += letters
                    batch += 1
                    stats.launched += 1
                    outcome = .launched
                } else {
                    stats.overBudget += 1
                    outcome = .overBudget
                }
            } else {
                stats.noFace += 1
                outcome = .noFace
            }
            if outcome == .noFace || outcome == .overBudget {
                stats.lastSkip = outcome
            }
            outcomes.append((word.index, outcome))
        }
        return outcomes
    }

    /// Забыть полёты (субтитры стёрли). Счётчики остаются.
    public mutating func reset() {
        flights = [:]
    }

    /// Букв ещё не на месте (летят или ждут вылета).
    public func flyingLetters(now: TimeInterval) -> Int {
        flights.values.reduce(0) { total, flight in
            total + (0 ..< flight.text.count).count { letterState(flight, letter: $0, now: now) != .landed }
        }
    }

    /// Летит ли слово с этим номером.
    public func isFlying(_ index: Int) -> Bool {
        flights[index] != nil
    }

    /// Рот, из которого вылетело слово (доли кадра выхода, y снизу); nil — не летит.
    public func mouth(of index: Int) -> CGPoint? {
        flights[index]?.mouth
    }

    /// Где буква `letter` слова `index`; слово не летит — на месте.
    public func state(of index: Int, letter: Int, now: TimeInterval) -> LetterState {
        guard let flight = flights[index] else {
            return .landed
        }
        return letterState(flight, letter: letter, now: now)
    }

    /// Место центра буквы на дуге: `progress` 0…1 от `start` к `target` (пиксели, y вверх). Квадратичная кривая
    /// Безье — парабола, как у брошенного камня: буква поднимается над ртом и строкой на `arc` и падает на место.
    public static func point(progress: Double, from start: CGPoint, to target: CGPoint, arc: Double) -> CGPoint {
        let t = min(max(progress, 0), 1)
        let control = CGPoint(x: start.x + (target.x - start.x) * 0.3, y: max(start.y, target.y) + arc)
        let a = (1 - t) * (1 - t), b = 2 * (1 - t) * t, c = t * t
        return CGPoint(x: a * start.x + b * control.x + c * target.x, y: a * start.y + b * control.y + c * target.y)
    }

    /// Размер буквы в полёте: вылетает маленькой, растёт, при приземлении чуть сплющивается и встаёт как в строке.
    public static func scale(progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        let grown = 0.4 + 0.6 * min(t / 0.6, 1)
        return t > 0.85 ? grown * (1 + 0.2 * sin(.pi * (t - 0.85) / 0.15)) : grown
    }

    /// Непрозрачность буквы в полёте: проявляется за первые 15 % пути.
    public static func opacity(progress: Double) -> Double {
        min(max(progress / 0.15, 0), 1)
    }

    /// Разброс места вылета буквы, −1…1: одно и то же для одной буквы во всех кадрах.
    public static func jitter(index: Int, letter: Int) -> Double {
        var state = UInt64(bitPattern: Int64(index)) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(letter) &* 0xBF58_476D_1CE4_E5B9
        state ^= state >> 31
        state = state &* 0x94D0_49BB_1331_11EB
        state ^= state >> 29
        return Double(state >> 11) / Double(1 << 52) - 1
    }
}

// MARK: - Private

private struct Flight: Sendable {
    let index: Int
    var text: String
    let start: TimeInterval
    let mouth: CGPoint
}

private extension LetterFlights {
    /// Пауза между буквами слова из `count` букв.
    func stagger(_ count: Int) -> TimeInterval {
        count > 1 ? min(configuration.letterGap, configuration.maxStagger / Double(count - 1)) : 0
    }

    func letterState(_ flight: Flight, letter: Int, now: TimeInterval) -> LetterState {
        let start = flight.start + Double(letter) * stagger(flight.text.count)
        guard now >= start else {
            return .waiting
        }
        let progress = (now - start) / configuration.flight
        return progress >= 1 ? .landed : .flying(progress)
    }

    func isLanded(_ flight: Flight, now: TimeInterval) -> Bool {
        let count = flight.text.count
        return now >= flight.start + Double(max(count - 1, 0)) * stagger(count) + configuration.flight
    }
}
