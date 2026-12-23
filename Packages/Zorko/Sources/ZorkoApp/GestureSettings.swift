import ZorkoGestures
import ZorkoProcessing

/// Настройки жестов из окна «Эффекты». Хранятся в `SettingsStore` как JSON; новые поля читаются
/// с умолчаниями, поэтому настройки прошлых версий не теряются. По умолчанию жесты выключены:
/// без них нагрузка как в 0.4.
public struct GestureSettings: Codable, Equatable, Sendable {
    public static let holdTimeRange: ClosedRange<Double> = 0.2 ... 1

    public var enabled = false
    /// Сколько поза должна продержаться в активной зоне, с («чувствительность»).
    public var holdTime = GestureConfiguration.defaultHoldTime
    /// Какие жесты включены и что делают.
    public var bindings = GestureBindings()
    /// Рисование в воздухе: цвет, толщина, отражение для собеседника.
    public var drawing = DrawingSettings()
    /// Что лежит на ладони.
    public var palmItem = PalmItemSettings()
    /// Шрифт и цвет цифр счёта на пальцах.
    public var reactionStyle = ReactionStyle()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, holdTime, bindings, drawing, palmItem, reactionStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = GestureSettings()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        holdTime = try container.decodeIfPresent(Double.self, forKey: .holdTime) ?? defaults.holdTime
        bindings = try container.decodeIfPresent(GestureBindings.self, forKey: .bindings) ?? defaults.bindings
        drawing = try container.decodeIfPresent(DrawingSettings.self, forKey: .drawing) ?? defaults.drawing
        palmItem = try container.decodeIfPresent(PalmItemSettings.self, forKey: .palmItem) ?? defaults.palmItem
        reactionStyle = try container.decodeIfPresent(ReactionStyle.self, forKey: .reactionStyle) ?? defaults.reactionStyle
    }

    /// Пороги распознавателя по этим настройкам.
    public var configuration: GestureConfiguration {
        GestureConfiguration(holdTime: min(max(holdTime, Self.holdTimeRange.lowerBound), Self.holdTimeRange.upperBound),
                             enabled: bindings.enabledGestures)
    }
}
