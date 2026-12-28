import Foundation
import ZorkoEffects

/// Набор Core Image из JSON: фильтры по порядку. Схема — `docs/effects-format.md`.
struct FilterChain: Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case number(Double)
        case numbers([Double])
    }

    struct Step: Equatable, Sendable {
        let kind: FilterKind
        /// Только заданные в файле, уже проверенные.
        let values: [String: Value]
    }

    static let version = 1
    static let maximumSteps = 12
    static let maximumBytes = 64 << 10

    let steps: [Step]

    init(parsing data: Data) throws {
        guard data.count <= Self.maximumBytes else {
            throw Self.failure("файл больше \(Self.maximumBytes >> 10) КБ")
        }
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw Self.failure("это не JSON")
        }
        let object = try Self.object(root, fields: ["version", "filters"], in: "набор")
        if let version = object["version"] {
            guard case .number(let number) = version, number >= 1, number.rounded() == number else {
                throw Self.failure("неверная версия")
            }
            guard number <= Double(Self.version) else {
                throw Self.failure("набор новее, чем понимает приложение, — обновите Zorko Oko")
            }
        }
        guard case .array(let filters) = object["filters"], !filters.isEmpty else {
            throw Self.failure("нужен список «filters» хотя бы с одним фильтром")
        }
        guard filters.count <= Self.maximumSteps else {
            throw Self.failure("фильтров \(filters.count), можно до \(Self.maximumSteps)")
        }
        steps = try filters.enumerated().map { try Self.step($1, place: "фильтр \($0 + 1)") }
    }
}

// MARK: - Private

/// JSON как есть: по нему причины отказа точнее, чем у `DecodingError`.
private enum JSONValue: Decodable {
    case null
    case bool
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if (try? container.decode(Bool.self)) != nil {
            self = .bool
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    var number: Double? {
        guard case .number(let number) = self else {
            return nil
        }
        return number
    }
}

private extension FilterChain {
    static func failure(_ reason: String) -> EffectError {
        .invalidContent("Набор Core Image: \(reason)")
    }

    /// Объект без незнакомых полей: опечатка не должна молча менять вид.
    static func object(_ value: JSONValue, fields: [String], in place: String) throws -> [String: JSONValue] {
        guard case .object(let object) = value else {
            throw failure("\(place) — это объект { … }")
        }
        if let unknown = object.keys.sorted().first(where: { !fields.contains($0) }) {
            throw failure("\(place): неизвестное поле «\(unknown)»")
        }
        return object
    }

    static func step(_ value: JSONValue, place: String) throws -> Step {
        let object = try object(value, fields: ["filter", "parameters"], in: place)
        guard case .string(let name) = object["filter"] else {
            throw failure("\(place): нет имени в поле «filter»")
        }
        guard let kind = FilterKind.all[name] else {
            throw failure("фильтр «\(name)» не разрешён")
        }
        guard let parameters = object["parameters"] else {
            return Step(kind: kind, values: [:])
        }
        guard case .object(let given) = parameters else {
            throw failure("\(name): «parameters» — это объект { … }")
        }
        var values: [String: Value] = [:]
        for (key, value) in given.sorted(by: { $0.key < $1.key }) {
            guard let parameter = kind.parameters.first(where: { $0.name == key }) else {
                throw failure("\(name): неизвестный параметр «\(key)»")
            }
            values[key] = try Self.value(value, of: parameter, in: name)
        }
        return Step(kind: kind, values: values)
    }

    static func value(_ value: JSONValue, of parameter: FilterParameter, in filter: String) throws -> Value {
        let place = "\(filter): «\(parameter.name)»"
        switch parameter.kind {
        case .number(let range), .length(let range, _), .angle(let range):
            guard let number = value.number else {
                throw failure("\(place) — это число")
            }
            guard range.contains(number) else {
                throw failure("\(place) — от \(text(range.lowerBound)) до \(text(range.upperBound)), а в файле \(text(number))")
            }
            return .number(number)
        case .point:
            return .numbers(try fractions(value, count: 2, hint: "\(place) — это [x, y], каждое от 0 до 1"))
        case .color:
            return .numbers(try fractions(value, count: 3, hint: "\(place) — это [r, g, b], каждое от 0 до 1"))
        }
    }

    static func fractions(_ value: JSONValue, count: Int, hint: String) throws -> [Double] {
        guard case .array(let items) = value, items.count == count else {
            throw failure(hint)
        }
        return try items.map { item in
            guard let number = item.number, (0 ... 1).contains(number) else {
                throw failure(hint)
            }
            return number
        }
    }

    static func text(_ number: Double) -> String {
        String(format: "%g", number)
    }
}
