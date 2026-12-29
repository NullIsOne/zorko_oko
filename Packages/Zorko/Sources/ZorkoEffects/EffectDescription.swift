import Foundation

/// `effect.json`: описание эффекта с версией файла. Старые версии переводятся в нынешнюю по шагам, более новые —
/// отказ с причиной. Версия формата эффекта — отдельно, внутри описания.
public enum EffectDescription {
    typealias Migration = @Sendable (inout [String: Any]) -> Void

    public static let fileName = "effect.json"
    /// Нынешняя версия файла.
    static let version = 1
    /// Шаги перехода: ключ — с какой версии.
    static let migrations: [Int: Migration] = [
        // Без версии — файл, написанный руками: id и имени может не быть.
        0: { object in
            if object["id"] == nil {
                object["id"] = UUID().uuidString
            }
            if object["name"] == nil {
                object["name"] = "Эффект"
            }
        },
    ]

    public static func encode(_ effect: CustomEffect) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Versioned(effect: effect))
    }

    public static func decode(_ data: Data) throws -> CustomEffect {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EffectError.damagedDescription("это не JSON")
        }
        let current = try migrate(object, to: version, migrations: migrations)
        do {
            return try JSONDecoder().decode(CustomEffect.self, from: try JSONSerialization.data(withJSONObject: current))
        } catch let error as DecodingError {
            throw EffectError.damagedDescription(reason(error))
        }
    }

    static func migrate(_ object: [String: Any], to version: Int, migrations: [Int: Migration]) throws -> [String: Any] {
        guard let start = (object["version"] ?? 0) as? Int, start >= 0 else {
            throw EffectError.damagedDescription("неверная версия")
        }
        guard start <= version else {
            throw EffectError.newerVersion
        }
        var current = object
        for step in start ..< version {
            migrations[step]?(&current)
        }
        current["version"] = version
        return current
    }
}

// MARK: - Private

private extension EffectDescription {
    struct Versioned: Encodable {
        enum CodingKeys: String, CodingKey {
            case version
        }

        let effect: CustomEffect

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(EffectDescription.version, forKey: .version)
            try effect.encode(to: encoder)
        }
    }

    static func reason(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _):
            return "нет поля «\(key.stringValue)»"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? "неверное содержимое" : "неверное поле «\(path)»"
        @unknown default:
            return "неверное содержимое"
        }
    }
}
