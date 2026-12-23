import Foundation

/// Язык распознавания.
public enum SpeechLanguage: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
    case russian = "ru"
    case english = "en"

    public var locale: Locale {
        switch self {
        case .russian: Locale(identifier: "ru_RU")
        case .english: Locale(identifier: "en_US")
        }
    }

    public var other: SpeechLanguage {
        self == .russian ? .english : .russian
    }
}

/// Слово с местом по звуку: секунды от начала звука, поданного распознавателю.
public struct TranscriptWord: Codable, Sendable, Equatable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// Почему выбран язык фразы: уверенность распознавателей и оценка языка по тексту (для отладки).
public struct LanguageDecision: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        /// Ответил только один распознаватель.
        case single
        /// Уверенность одного заметно выше.
        case confidence
        /// Уверенность почти равна: решил язык текста (`NLLanguageRecognizer`).
        case text
        /// Ничего не различает: остался прежний язык.
        case previous
        /// Один распознал на том же звуке в разы больше слов: второй его почти не понял.
        case coverage
    }

    public var reason: Reason
    /// Уверенность финального результата каждого распознавателя, 0…1; nil — не прислал или не умеет.
    public var confidence: [SpeechLanguage: Double]
    /// Насколько текст каждого распознавателя похож на его язык, 0…1.
    public var textScore: [SpeechLanguage: Double]

    public init(reason: Reason, confidence: [SpeechLanguage: Double] = [:], textScore: [SpeechLanguage: Double] = [:]) {
        self.reason = reason
        self.confidence = confidence
        self.textScore = textScore
    }
}

/// Что распознано. Промежуточный результат (`isFinal == false`) — текущий вариант незаконченной фразы: следующий
/// заменяет его целиком. Финальный — фраза закончена, её текст больше не меняется, следующие обновления
/// начинают новую фразу.
public struct TranscriptUpdate: Codable, Sendable, Equatable {
    public var text: String
    public var isFinal: Bool
    public var language: SpeechLanguage
    /// Слова со временем по звуку; может быть пустым (промежуточные результаты часто без времени).
    public var words: [TranscriptWord]
    /// Уверенность фразы, 0…1; nil — распознаватель не дал.
    public var confidence: Double?
    /// До какого места звука (с от начала) распознано.
    public var audioEnd: TimeInterval
    /// Как выбран язык (только у финальных при автоопределении).
    public var decision: LanguageDecision?

    public init(text: String, isFinal: Bool, language: SpeechLanguage, words: [TranscriptWord] = [],
                confidence: Double? = nil, audioEnd: TimeInterval, decision: LanguageDecision? = nil) {
        self.text = text
        self.isFinal = isFinal
        self.language = language
        self.words = words
        self.confidence = confidence
        self.audioEnd = audioEnd
        self.decision = decision
    }
}
