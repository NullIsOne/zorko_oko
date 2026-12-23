import Foundation

/// Выравнивание распознанного по сказанному (по словам, как в WER): какое распознанное слово к какому сказанному
/// относится. Нужно, чтобы понять язык фразы по эталону и посчитать ошибки отдельно для русских и английских слов.
public struct WordAlignment: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case match(reference: Int, hypothesis: Int)
        case substitution(reference: Int, hypothesis: Int)
        case deletion(reference: Int)
        case insertion(hypothesis: Int)
    }

    public let reference: [String]
    public let hypothesis: [String]
    public let steps: [Step]

    /// Слова уже нормализованы (`WordErrorRate.normalized`).
    public init(reference: [String], hypothesis: [String]) {
        self.reference = reference
        self.hypothesis = hypothesis
        steps = Self.align(reference, hypothesis)
    }

    /// Ошибок: замены, пропуски и вставки.
    public var errors: Int {
        steps.reduce(0) { count, step in
            if case .match = step {
                return count
            }
            return count + 1
        }
    }

    /// Распознанное слово → сказанное (совпало или заменено); nil — лишнее слово.
    public var referenceIndex: [Int?] {
        var result = [Int?](repeating: nil, count: hypothesis.count)
        for step in steps {
            switch step {
            case let .match(reference, hypothesis), let .substitution(reference, hypothesis):
                result[hypothesis] = reference
            case .deletion, .insertion:
                break
            }
        }
        return result
    }

    /// Ошибки по языку сказанного слова (кириллица — ru, латиница — en). Вставка относится к языку
    /// предыдущего сказанного слова.
    public func errors(by language: (String) -> SpeechLanguage?) -> [SpeechLanguage: WordErrorRate] {
        var result: [SpeechLanguage: WordErrorRate] = [:]
        for word in reference {
            if let language = language(word) {
                result[language, default: .zero].words += 1
            }
        }
        var lastReference: Int?
        for step in steps {
            let index: Int?
            var isError = true
            switch step {
            case let .match(reference, _):
                index = reference
                isError = false
            case let .substitution(reference, _), let .deletion(reference):
                index = reference
            case .insertion:
                index = lastReference
            }
            if let index {
                lastReference = index
                if isError, let language = language(reference[index]) {
                    result[language, default: .zero].errors += 1
                }
            }
        }
        return result
    }

    /// Язык слова по буквам: кириллица — ru, латиница — en, цифры — nil.
    public static func language(of word: String) -> SpeechLanguage? {
        for scalar in word.unicodeScalars {
            if (0x0400 ... 0x04FF).contains(scalar.value) {
                return .russian
            }
            if CharacterSet.letters.contains(scalar), scalar.isASCII {
                return .english
            }
        }
        return nil
    }
}

// MARK: - Private

private extension WordAlignment {
    /// Левенштейн по словам с обратным ходом.
    static func align(_ reference: [String], _ hypothesis: [String]) -> [Step] {
        let rows = reference.count, columns = hypothesis.count
        var cost = [[Int]](repeating: [Int](repeating: 0, count: columns + 1), count: rows + 1)
        for row in 0 ... rows {
            cost[row][0] = row
        }
        for column in 0 ... columns {
            cost[0][column] = column
        }
        for row in stride(from: 1, through: rows, by: 1) {
            for column in stride(from: 1, through: columns, by: 1) {
                let same = reference[row - 1] == hypothesis[column - 1]
                cost[row][column] = min(cost[row - 1][column - 1] + (same ? 0 : 1),
                                        cost[row - 1][column] + 1, cost[row][column - 1] + 1)
            }
        }
        var steps: [Step] = []
        var row = rows, column = columns
        while row > 0 || column > 0 {
            if row > 0, column > 0 {
                let same = reference[row - 1] == hypothesis[column - 1]
                if cost[row][column] == cost[row - 1][column - 1] + (same ? 0 : 1) {
                    steps.append(same ? .match(reference: row - 1, hypothesis: column - 1)
                        : .substitution(reference: row - 1, hypothesis: column - 1))
                    row -= 1
                    column -= 1
                    continue
                }
            }
            if row > 0, cost[row][column] == cost[row - 1][column] + 1 {
                steps.append(.deletion(reference: row - 1))
                row -= 1
            } else {
                steps.append(.insertion(hypothesis: column - 1))
                column -= 1
            }
        }
        return steps.reversed()
    }
}
