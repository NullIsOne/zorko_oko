import Foundation

/// Что рисовать субтитрами в этот момент.
public struct SubtitleFrame: Sendable, Equatable {
    /// Строки сверху вниз, не больше `SubtitleLayout.Configuration.maxLines`.
    public var lines: [String]
    /// Прозрачность всей надписи, 0…1: после тишины строки гаснут.
    public var opacity: Double
    /// Слова каждой строки: сквозной номер и место в строке (для букв, летящих изо рта). Куски разрезанного
    /// длинного слова сюда не попадают.
    public var words: [[PlacedWord]]

    public static let empty = SubtitleFrame(lines: [], opacity: 0)

    public init(lines: [String], opacity: Double, words: [[PlacedWord]] = []) {
        self.lines = lines
        self.opacity = opacity
        self.words = words
    }

    public var isVisible: Bool { !lines.isEmpty && opacity > 0 }
}

/// Раскладка субтитров по строкам, без шрифтов и Core Text: ширину текста меряет переданная функция (в долях
/// ширины кадра), поэтому всё считается на синтетике.
///
/// Текст — законченные фразы и текущий промежуточный вариант: следующий вариант заменяет прошлый, а финал
/// с тем же текстом даёт те же строки (не мигает). Строки — не шире `maxWidth`, слово длиннее строки режется
/// по буквам. Видны последние `maxLines` строк: старые слова уходят вверх и забываются. После `holdTime` без
/// новых слов надпись за `fadeTime` гаснет, и следующая фраза начинается с чистой строки.
/// Слово в строке субтитров.
public struct PlacedWord: Sendable, Equatable, Hashable {
    /// Сквозной номер слова: растёт с каждым новым словом и не повторяется, пока раскладку не создали заново.
    /// Слово на том же месте промежуточного варианта и в его финале сохраняет номер, даже если текст поправили.
    public var index: Int
    public var text: String
    /// С какой буквы (`Character`) строки начинается.
    public var offset: Int

    public init(index: Int, text: String, offset: Int) {
        self.index = index
        self.text = text
        self.offset = offset
    }
}

public struct SubtitleLayout: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var maxLines = 2
        /// Ширина строки, доля ширины кадра.
        public var maxWidth = 0.8
        /// Сколько надпись держится после последнего обновления, с.
        public var holdTime: TimeInterval = 3
        /// За сколько гаснет, с.
        public var fadeTime: TimeInterval = 0.5

        public init() {}
    }

    public let configuration: Configuration

    /// Слова законченных фраз, которые ещё могут быть видны: текст и сквозной номер.
    private var committed: [(text: String, index: Int)] = []
    /// Слова текущего промежуточного варианта.
    private var volatile: [(text: String, index: Int)] = []
    /// Номера мест промежуточного варианта: слово на том же месте сохраняет номер, даже если вариант
    /// становился короче. Финал их сбрасывает: слова следующей фразы — новые, даже если финал короче
    /// показанного варианта.
    private var slots: [Int] = []
    private var nextIndex = 0
    private var lastUpdate: TimeInterval = -.infinity

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Пришло распознавание: промежуточный вариант заменяет прошлый, финал закрепляет фразу.
    public mutating func apply(text: String, isFinal: Bool, now: TimeInterval) {
        if now - lastUpdate >= configuration.holdTime + configuration.fadeTime {
            forgetAll()
        }
        let words = Self.words(text).enumerated().map { position, word in
            (text: word, index: slot(position))
        }
        if isFinal {
            committed += words
            volatile = []
            slots = []
        } else {
            volatile = words
        }
        lastUpdate = now
    }

    /// Всё стереть (субтитры выключили, сменился язык настройки).
    public mutating func clear() {
        forgetAll()
        lastUpdate = -.infinity
    }

    /// Строки и прозрачность на момент `now`; `measure` — ширина строки в долях ширины кадра. Слова, ушедшие
    /// за верхнюю строку, забываются.
    public mutating func frame(now: TimeInterval, measure: (String) -> Double) -> SubtitleFrame {
        let age = now - lastUpdate
        let opacity = age <= configuration.holdTime ? 1
            : max(0, 1 - (age - configuration.holdTime) / configuration.fadeTime)
        guard opacity > 0 else {
            forgetAll()
            return .empty
        }
        let all = committed + volatile
        guard !all.isEmpty else {
            return .empty
        }
        let wrapped = Self.wrap(all.map(\.text), maxWidth: configuration.maxWidth, measure: measure)
        let visible = wrapped.suffix(configuration.maxLines)
        let words = visible.map { line in
            line.places.map { PlacedWord(index: all[$0.word].index, text: all[$0.word].text, offset: $0.offset) }
        }
        let hidden = wrapped.count - configuration.maxLines
        if hidden > 0 {
            // Забываем только закреплённые слова: промежуточный вариант ещё может поменяться целиком.
            let forgotten = min(wrapped.prefix(hidden).map(\.wordCount).reduce(0, +), committed.count)
            committed.removeFirst(forgotten)
        }
        return SubtitleFrame(lines: visible.map(\.text), opacity: opacity, words: words)
    }

    /// Слова по строкам не шире `maxWidth`. Слово шире строки режется по буквам (без переноса по слогам).
    public static func wrap(_ words: [String], maxWidth: Double, measure: (String) -> Double) -> [WrappedLine] {
        var lines: [WrappedLine] = []
        var current: [String] = []
        // Сколько слов начинается в этой строке (хвост разрезанного слова — не новое слово).
        var started = 0
        var places: [WordPlace] = []
        func flush() {
            if !current.isEmpty {
                lines.append(WrappedLine(text: current.joined(separator: " "), wordCount: started, places: places))
            }
            current = []
            started = 0
            places = []
        }
        for (index, word) in words.enumerated() {
            let candidate = (current + [word]).joined(separator: " ")
            if measure(candidate) <= maxWidth {
                let offset = current.isEmpty ? 0 : current.joined(separator: " ").count + 1
                places.append(WordPlace(word: index, offset: offset))
                current.append(word)
                started += 1
                continue
            }
            flush()
            guard measure(word) > maxWidth else {
                current = [word]
                started = 1
                places = [WordPlace(word: index, offset: 0)]
                continue
            }
            var pieces = split(word, maxWidth: maxWidth, measure: measure)
            let last = pieces.removeLast()
            for (index, piece) in pieces.enumerated() {
                lines.append(WrappedLine(text: piece, wordCount: index == 0 ? 1 : 0))
            }
            current = [last]
            started = pieces.isEmpty ? 1 : 0
        }
        flush()
        return lines
    }

    static func words(_ text: String) -> [String] {
        text.split { $0.isWhitespace }.map(String.init)
    }
}

/// Строка раскладки и сколько слов в ней начинается.
public struct WrappedLine: Sendable, Equatable {
    public var text: String
    public var wordCount: Int
    /// Целые слова строки: номер в списке слов и с какой буквы строки начинается.
    public var places: [WordPlace] = []
}

/// Место слова в строке: номер в списке слов и первая буква (`Character`) в строке.
public struct WordPlace: Sendable, Equatable {
    public var word: Int
    public var offset: Int
}

// MARK: - Private

private extension SubtitleLayout {
    /// Забыть все слова; номера следующих слов — дальше, без повторов.
    mutating func forgetAll() {
        committed = []
        volatile = []
        slots = []
    }

    /// Номер слова на месте `position` промежуточного варианта; новое место — новый номер.
    mutating func slot(_ position: Int) -> Int {
        while slots.count <= position {
            slots.append(nextIndex)
            nextIndex += 1
        }
        return slots[position]
    }

    /// Слово по кускам не шире `maxWidth` (хотя бы по букве).
    static func split(_ word: String, maxWidth: Double, measure: (String) -> Double) -> [String] {
        var pieces: [String] = []
        var piece = ""
        for character in word {
            if !piece.isEmpty, measure(piece + String(character)) > maxWidth {
                pieces.append(piece)
                piece = ""
            }
            piece.append(character)
        }
        if !piece.isEmpty {
            pieces.append(piece)
        }
        return pieces
    }
}
