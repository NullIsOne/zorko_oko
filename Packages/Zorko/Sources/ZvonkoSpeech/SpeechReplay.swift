import Foundation

/// Разбор «Записи речи для разбора»: WER по тому, что сказано (reference.txt рядом с записью), задержки
/// и выбор языка. Чистый код: считает по записанным обновлениям, распознаватель не нужен.
///
/// reference.txt — что сказано на самом деле, обычным текстом. Первая строка `# язык: ru` или `# язык: en`
/// (запись на одном языке) по желанию: это язык фразы, которую не удалось сопоставить с эталоном.
///
/// Считается то, что видел зритель: финальные фразы и промежуточный хвост после последней (запись остановили
/// раньше финала). Язык фразы — по буквам сопоставленных с ней сказанных слов (кириллица — ru, латиница — en).
public struct SpeechReplay: Sendable, Equatable {
    /// Где в речи пришёл промежуточный текст.
    public enum Place: String, Sendable, CaseIterable {
        /// Первый текст новой фразы.
        case start = "начало фразы"
        /// Первый текст на другом языке, чем прошлый промежуточный.
        case languageSwitch = "смена языка"
        case middle = "середина"
    }

    public var phrases: Int
    public var languages: [SpeechLanguage: Int]
    /// Задержки «конец слова → текст» промежуточных и финальных результатов, с.
    public var latencies: [TimeInterval]
    public var partialLatencies: [TimeInterval] = []
    public var finalLatencies: [TimeInterval] = []
    public var wer: WordErrorRate?
    /// Ошибки по языку сказанных слов.
    public var werByLanguage: [SpeechLanguage: WordErrorRate] = [:]
    /// Язык записи из reference.txt.
    public var expectedLanguage: SpeechLanguage?
    /// Фраз с известным языком и из них с верно выбранным.
    public var judgedPhrases = 0
    public var correctPhrases = 0
    /// Слов в финальных фразах, которые повторяют уже показанный звук.
    public var repeatedWords = 0
    /// Слов в промежуточном хвосте после последней финальной фразы.
    public var tailWords = 0
    /// Медленные промежуточные (не быстрее p90): сколько где; самая большая задержка по месту.
    public var slowPlaces: [Place: Int] = [:]
    public var maxByPlace: [Place: TimeInterval] = [:]

    public static func run(_ recording: SpeechRecording, reference: String?) -> SpeechReplay {
        let finals = recording.finals.filter { !WordErrorRate.normalized($0.text).isEmpty }
        var languages: [SpeechLanguage: Int] = [:]
        for final in finals {
            languages[final.language, default: 0] += 1
        }
        let tail = Self.tail(of: recording)
        let parsed = reference.map(parse)
        var replay = SpeechReplay(phrases: finals.count, languages: languages,
                                  latencies: recording.entries.compactMap(\.latency), expectedLanguage: parsed?.language)
        replay.partialLatencies = recording.entries.filter { !$0.update.isFinal }.compactMap(\.latency)
        replay.finalLatencies = recording.entries.filter(\.update.isFinal).compactMap(\.latency)
        replay.tailWords = WordErrorRate.normalized(tail ?? "").count
        replay.repeatedWords = Self.repeatedWords(finals)
        replay.measurePlaces(recording)
        if let parsed {
            replay.compare(finals: finals, tail: tail, reference: parsed.text)
        }
        return replay
    }

    /// Доля фраз с верно выбранным языком; nil — язык не определить.
    public var languageAccuracy: Double? {
        judgedPhrases == 0 ? nil : Double(correctPhrases) / Double(judgedPhrases)
    }

    /// Медиана и 90-й процентиль задержки, с.
    public var latencySummary: (median: Double, p90: Double)? {
        Self.summary(latencies).map { ($0.median, $0.p90) }
    }

    /// Медиана, 90-й процентиль и максимум, с.
    public static func summary(_ values: [TimeInterval]) -> (median: Double, p90: Double, max: Double)? {
        guard let last = values.max() else {
            return nil
        }
        let sorted = values.sorted()
        return (sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))], last)
    }

    /// Отчёт для печати (без текста речи: только числа).
    public func text(title: String) -> String {
        var lines = ["== \(title)", "Фраз: \(phrases) (ru \(languages[.russian] ?? 0), en \(languages[.english] ?? 0))"]
        if let wer {
            lines.append(String(format: "WER: %.1f %% (%d ошибок на %d слов)", wer.rate * 100, wer.errors, wer.words))
            for language in SpeechLanguage.allCases {
                if let part = werByLanguage[language], part.words > 0 {
                    lines.append(String(format: "  слова %@: %.1f %% (%d на %d)", language.rawValue, part.rate * 100,
                                        part.errors, part.words))
                }
            }
            lines.append("Повторов уже показанного: \(repeatedWords) слов; хвост без финала: \(tailWords) слов")
        }
        if let accuracy = languageAccuracy {
            lines.append(String(format: "Язык фразы выбран верно: %.0f %% (%d из %d)", accuracy * 100, correctPhrases,
                                judgedPhrases))
        }
        for (name, values) in [("промежуточные", partialLatencies), ("финальные", finalLatencies)] {
            if let summary = Self.summary(values) {
                lines.append(String(format: "Задержка, %@ (%d): медиана %.0f мс, p90 %.0f мс, максимум %.0f мс", name,
                                    values.count, summary.median * 1000, summary.p90 * 1000, summary.max * 1000))
            }
        }
        if !slowPlaces.isEmpty {
            let places = Place.allCases.map { place in
                String(format: "%@ %d (макс %.0f мс)", place.rawValue, slowPlaces[place] ?? 0,
                       (maxByPlace[place] ?? 0) * 1000)
            }
            lines.append("Медленные промежуточные (от p90): " + places.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Private

private extension SpeechReplay {
    static func parse(_ reference: String) -> (text: String, language: SpeechLanguage?) {
        var lines = reference.components(separatedBy: .newlines)
        var language: SpeechLanguage?
        if let first = lines.first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("#") {
            let value = first.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            language = value.flatMap(SpeechLanguage.init(rawValue:))
            lines.removeFirst()
        }
        return (lines.joined(separator: " "), language)
    }

    /// Последний промежуточный текст после последней финальной фразы: он так и остался на экране.
    static func tail(of recording: SpeechRecording) -> String? {
        guard let last = recording.entries.last, !last.update.isFinal else {
            return nil
        }
        return last.update.text
    }

    /// Слова финальных фраз, начинающиеся раньше конца уже показанного звука.
    static func repeatedWords(_ finals: [TranscriptUpdate]) -> Int {
        var shownEnd: TimeInterval?
        var count = 0
        for final in finals {
            if let shownEnd {
                count += final.words.filter { $0.start < shownEnd - LanguageChooser.overlapTolerance }.count
            }
            shownEnd = max(shownEnd ?? final.audioEnd, final.audioEnd)
        }
        return count
    }

    mutating func compare(finals: [TranscriptUpdate], tail: String?, reference: String) {
        let phraseWords = finals.map { WordErrorRate.normalized($0.text) }
        let hypothesis = phraseWords.flatMap(\.self) + WordErrorRate.normalized(tail ?? "")
        let alignment = WordAlignment(reference: WordErrorRate.normalized(reference), hypothesis: hypothesis)
        wer = WordErrorRate(errors: alignment.errors, words: alignment.reference.count)
        werByLanguage = alignment.errors(by: WordAlignment.language(of:))
        let referenceIndex = alignment.referenceIndex
        var offset = 0
        for (final, words) in zip(finals, phraseWords) {
            var votes: [SpeechLanguage: Int] = [:]
            for index in offset ..< offset + words.count {
                if let said = referenceIndex[index], let language = WordAlignment.language(of: alignment.reference[said]) {
                    votes[language, default: 0] += 1
                }
            }
            offset += words.count
            let winner = votes.max { $0.value < $1.value || ($0.value == $1.value && $0.key != final.language) }
            guard let expected = winner?.key ?? expectedLanguage else {
                continue
            }
            judgedPhrases += 1
            if final.language == expected {
                correctPhrases += 1
            }
        }
    }

    /// Где пришли медленные промежуточные: начало фразы, смена языка или середина.
    mutating func measurePlaces(_ recording: SpeechRecording) {
        guard let threshold = Self.summary(partialLatencies)?.p90 else {
            return
        }
        var inPhrase = false
        var lastPartialLanguage: SpeechLanguage?
        for entry in recording.entries {
            guard !entry.update.isFinal else {
                inPhrase = false
                continue
            }
            let language = entry.update.language
            let place: Place = if let lastPartialLanguage, lastPartialLanguage != language {
                .languageSwitch
            } else if !inPhrase {
                .start
            } else {
                .middle
            }
            inPhrase = true
            lastPartialLanguage = language
            guard let latency = entry.latency else {
                continue
            }
            maxByPlace[place] = max(maxByPlace[place] ?? 0, latency)
            if latency >= threshold {
                slowPlaces[place, default: 0] += 1
            }
        }
    }
}
