import Foundation
import NaturalLanguage

/// Автоопределение ru/en: два распознавателя слушают один звук, на каждую фразу выбирается язык.
///
/// Пока фраза не закончена, показывается промежуточный вариант языка, выбранного последним (сначала русский).
/// Когда приходит финальный результат, ждём финала второго распознавателя (не дольше `finalWait`) и выбираем.
/// Если один распознал на том же звуке в разы больше слов, берём его: короткий финал «. Any questions» не должен
/// заменять длинную русскую фразу. Иначе — по уверенности; если она почти равна или её нет — по тексту
/// (`NLLanguageRecognizer`), иначе остаётся прежний язык. Фразы распознаватели режут по-разному, поэтому уже показанный звук (`committedEnd`) второй раз
/// не показывается: слова из него отбрасываются и у финалов, и у промежуточных вариантов (распознаватель, который
/// фразу ещё не закрыл, продолжает присылать её целиком с начала).
///
/// Чистая логика без часов: время приходит снаружи, `tick` зовётся часто (на каждом куске звука).
public struct LanguageChooser: Sendable {
    /// Разница уверенности, с которой она решает сама.
    public static let confidenceMargin = 0.05
    /// Сколько ждать финала второго распознавателя, с.
    public static let finalWait: TimeInterval = 1
    /// Слово из уже показанного звука, если начинается раньше `committedEnd` больше чем на это, с.
    public static let overlapTolerance: TimeInterval = 0.1
    /// Выбор по числу слов: у длинного варианта не меньше стольких слов…
    public static let coverageMinimumWords = 6
    /// …и во столько раз больше, чем у короткого.
    public static let coverageRatio = 3

    /// Язык последней фразы: его промежуточные варианты и показываются.
    public private(set) var current: SpeechLanguage
    /// До какого места звука фразы уже показаны, с.
    public private(set) var committedEnd: TimeInterval = 0

    private var pending: [SpeechLanguage: Pending] = [:]
    private var latest: [SpeechLanguage: TranscriptUpdate] = [:]

    public init(initial: SpeechLanguage = .russian) {
        current = initial
    }

    /// Ждём финала второго распознавателя: фраза закончена, язык ещё не выбран.
    public var isDeciding: Bool { !pending.isEmpty }

    /// Обновление от распознавателя языка `update.language`; что показать.
    public mutating func receive(_ update: TranscriptUpdate, now: TimeInterval) -> [TranscriptUpdate] {
        guard update.isFinal else {
            latest[update.language] = update
            // Пока решается прошлая фраза, новые варианты придерживаем: иначе они встанут раньше её финала.
            guard update.language == current, pending.isEmpty, let fresh = trimmed(update) else {
                return []
            }
            return [fresh]
        }
        latest[update.language] = nil
        guard let trimmed = trimmed(update) else {
            return []
        }
        pending[update.language] = Pending(update: trimmed, received: now)
        guard pending.count == SpeechLanguage.allCases.count else {
            return []
        }
        return decide(now: now).map { [$0] } ?? []
    }

    /// Время идёт: финал второго распознавателя не пришёл за `finalWait` — решаем с тем, что есть.
    public mutating func tick(now: TimeInterval) -> [TranscriptUpdate] {
        guard let oldest = pending.values.map(\.received).min(), now - oldest >= Self.finalWait else {
            return []
        }
        return decide(now: now).map { [$0] } ?? []
    }

    /// Распознавание остановлено: решить фразу сразу, без ожидания, и выдать последний промежуточный вариант
    /// выбранного языка финалом — показанный текст не должен пропадать.
    public mutating func flush() -> [TranscriptUpdate] {
        var result: [TranscriptUpdate] = []
        // Решение забывает промежуточный вариант победителя, а он может быть уже следующей фразой.
        let partials = latest
        if !pending.isEmpty, let decided = decide(now: 0, force: true) {
            result.append(decided)
        }
        if var tail = partials[current].flatMap(trimmed), Self.wordCount(tail.text) > 0 {
            tail.isFinal = true
            tail.decision = LanguageDecision(reason: .single, confidence: tail.confidence.map { [current: $0] } ?? [:])
            committedEnd = max(committedEnd, tail.audioEnd)
            result.append(tail)
        }
        pending = [:]
        latest = [:]
        return result
    }

    /// Сменился микрофон или распознавание началось заново: время звука снова с нуля.
    public mutating func resetAudioTime() {
        pending = [:]
        latest = [:]
        committedEnd = 0
    }

    /// Насколько текст похож на язык, 0…1.
    public static func textScore(_ text: String, language: SpeechLanguage) -> Double {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.russian, .english]
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        return hypotheses[language == .russian ? .russian : .english] ?? 0
    }

    /// Сколько в тексте слов с буквами (точки и цифры не считаются).
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count { $0.contains(where: \.isLetter) }
    }
}

// MARK: - Private

private struct Pending: Sendable {
    var update: TranscriptUpdate
    var received: TimeInterval
}

private extension LanguageChooser {
    /// Обновление без уже показанного звука; nil — показывать нечего.
    func trimmed(_ update: TranscriptUpdate) -> TranscriptUpdate? {
        guard update.audioEnd > committedEnd + Self.overlapTolerance else {
            return nil
        }
        guard !update.words.isEmpty else {
            return update
        }
        let fresh = update.words.filter { $0.start >= committedEnd - Self.overlapTolerance }
        guard !fresh.isEmpty else {
            return nil
        }
        guard fresh.count < update.words.count else {
            return update
        }
        var result = update
        result.words = fresh
        result.text = fresh.map(\.text).joined(separator: " ")
        return result
    }

    /// Выбрать язык фразы. nil — победил язык, у которого есть только промежуточный вариант, а ждём его финала
    /// ещё меньше `2 × finalWait`: подождём ещё (`force` — не ждать).
    mutating func decide(now: TimeInterval, force: Bool = false) -> TranscriptUpdate? {
        let finals = pending.mapValues(\.update)
        var candidates = finals
        // Второй финала не дал: его текущий вариант той же фразы тоже кандидат.
        for language in SpeechLanguage.allCases where candidates[language] == nil {
            if let partial = latest[language].flatMap(trimmed), !partial.text.isEmpty {
                candidates[language] = partial
            }
        }
        let (language, decision) = choose(candidates, finals: finals)
        let waited = now - (pending.values.map(\.received).min() ?? now)
        if !force, finals[language] == nil, waited < 2 * Self.finalWait {
            return nil
        }
        guard var result = finals[language] ?? candidates[language] else {
            return nil
        }
        result.isFinal = true
        result.decision = decision
        current = language
        committedEnd = max(committedEnd, result.audioEnd)
        pending = [:]
        latest[language] = nil
        return result
    }

    func choose(_ candidates: [SpeechLanguage: TranscriptUpdate],
                finals: [SpeechLanguage: TranscriptUpdate]) -> (SpeechLanguage, LanguageDecision) {
        let confidence = candidates.compactMapValues(\.confidence)
        guard candidates.count == 2 else {
            let only = candidates.keys.first ?? current
            return (only, LanguageDecision(reason: .single, confidence: confidence))
        }
        if let longer = Self.coverageWinner(candidates) {
            return (longer, LanguageDecision(reason: .coverage, confidence: confidence))
        }
        if let russian = confidence[.russian], let english = confidence[.english],
           abs(russian - english) >= Self.confidenceMargin {
            return (russian > english ? .russian : .english, LanguageDecision(reason: .confidence, confidence: confidence))
        }
        var scores: [SpeechLanguage: Double] = [:]
        for (language, update) in candidates {
            scores[language] = Self.textScore(update.text, language: language)
        }
        let russian = scores[.russian] ?? 0
        let english = scores[.english] ?? 0
        guard abs(russian - english) >= Self.confidenceMargin else {
            return (current, LanguageDecision(reason: .previous, confidence: confidence, textScore: scores))
        }
        return (russian > english ? .russian : .english,
                LanguageDecision(reason: .text, confidence: confidence, textScore: scores))
    }

    /// Язык, распознавший на общем звуке в `coverageRatio` раз больше слов; nil — сравнимо.
    static func coverageWinner(_ candidates: [SpeechLanguage: TranscriptUpdate]) -> SpeechLanguage? {
        guard let sharedEnd = candidates.values.map(\.audioEnd).min() else {
            return nil
        }
        let counts = candidates.mapValues { update in
            update.words.isEmpty
                ? wordCount(update.text)
                : wordCount(update.words.filter { $0.start < sharedEnd }.map(\.text).joined(separator: " "))
        }
        guard let longer = counts.max(by: { $0.value < $1.value }), let shorter = counts.values.min(),
              longer.value >= coverageMinimumWords, shorter * coverageRatio < longer.value else {
            return nil
        }
        return longer.key
    }
}
