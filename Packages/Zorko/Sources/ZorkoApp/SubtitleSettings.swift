import ZorkoProcessing

/// На каком языке распознавать речь для субтитров.
public enum SubtitleLanguage: String, Codable, CaseIterable, Sendable {
    /// Сам: русский или английский на каждую фразу.
    case auto
    case russian
    case english

    public var title: String {
        switch self {
        case .auto: "Авто: русский или английский"
        case .russian: "Только русский"
        case .english: "Только английский"
        }
    }
}

/// Настройки субтитров из окна «Эффекты». Хранятся в `SettingsStore` как JSON; новые поля читаются
/// с умолчаниями. По умолчанию субтитры выключены: распознавание не работает и звук не отводится.
public struct SubtitleSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var language = SubtitleLanguage.auto
    /// Шрифт, размер, цвета и положение.
    public var style = SubtitleStyle()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, language, style
    }

    /// Новые поля и незнакомый язык читаются с умолчаниями.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SubtitleSettings()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        let language = try container.decodeIfPresent(String.self, forKey: .language)
        self.language = language.flatMap(SubtitleLanguage.init(rawValue:)) ?? defaults.language
        style = try container.decodeIfPresent(SubtitleStyle.self, forKey: .style) ?? defaults.style
    }
}
