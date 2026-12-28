import ZorkoVision

/// Настройки осанки из окна «Эффекты» и эталоны «как сижу ровно». Хранятся в `SettingsStore` как JSON; новые
/// поля читаются с умолчаниями. По умолчанию выключено: лицо ради осанки не ищется, глубина не включается.
public struct PostureSettings: Codable, Equatable, Sendable {
    /// Как часто можно напоминать, мин.
    public static let intervals = [5, 10, 20, 30]

    public var enabled = false
    public var sensitivity = PostureSensitivity.medium
    /// Не чаще раза в столько минут — одно из `intervals`.
    public var reminderMinutes = 10
    /// Эталоны по камерам (`PostureSource.key`): Kinect и каждая вебка стоят по-своему.
    public private(set) var references: [String: PostureReference] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, sensitivity, reminderMinutes, references
    }

    /// Новые поля, незнакомые чувствительность и интервал читаются с умолчаниями; непонятные эталоны — как
    /// будто их нет: их можно запомнить заново.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PostureSettings()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        let sensitivity = try container.decodeIfPresent(String.self, forKey: .sensitivity)
        self.sensitivity = sensitivity.flatMap(PostureSensitivity.init(rawValue:)) ?? defaults.sensitivity
        let minutes = try container.decodeIfPresent(Int.self, forKey: .reminderMinutes) ?? defaults.reminderMinutes
        reminderMinutes = Self.intervals.contains(minutes) ? minutes : defaults.reminderMinutes
        references = (try? container.decodeIfPresent([String: PostureReference].self, forKey: .references)) ?? [:]
    }

    public subscript(source: PostureSource) -> PostureReference? {
        get { references[source.key] }
        set { references[source.key] = newValue }
    }
}
