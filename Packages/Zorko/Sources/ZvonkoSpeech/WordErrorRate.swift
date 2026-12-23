import Foundation

/// Ошибка распознавания по словам (WER): замены, вставки и пропуски относительно того, что сказано, делённые
/// на число сказанных слов. Регистр, пунктуация и «ё/е» не считаются ошибкой.
public struct WordErrorRate: Sendable, Equatable {
    public var errors: Int
    public var words: Int

    public var rate: Double { words == 0 ? 0 : Double(errors) / Double(words) }

    public static let zero = WordErrorRate(errors: 0, words: 0)

    public static func + (lhs: WordErrorRate, rhs: WordErrorRate) -> WordErrorRate {
        WordErrorRate(errors: lhs.errors + rhs.errors, words: lhs.words + rhs.words)
    }

    public static func += (lhs: inout WordErrorRate, rhs: WordErrorRate) {
        lhs = lhs + rhs
    }

    /// `reference` — что сказано, `hypothesis` — что распознано.
    public static func compute(reference: String, hypothesis: String) -> WordErrorRate {
        let said = normalized(reference), heard = normalized(hypothesis)
        guard !said.isEmpty else {
            return WordErrorRate(errors: heard.count, words: 0)
        }
        // Расстояние Левенштейна по словам, построчно.
        var previous = Array(0 ... heard.count)
        for (row, word) in said.enumerated() {
            var current = [row + 1] + [Int](repeating: 0, count: heard.count)
            for (column, candidate) in heard.enumerated() {
                let substitution = previous[column] + (word == candidate ? 0 : 1)
                current[column + 1] = min(substitution, previous[column + 1] + 1, current[column] + 1)
            }
            previous = current
        }
        return WordErrorRate(errors: previous[heard.count], words: said.count)
    }

    /// Слова в нижнем регистре без пунктуации, «ё» → «е».
    public static func normalized(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'-")).inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'-")) }
            .filter { !$0.isEmpty }
    }
}
