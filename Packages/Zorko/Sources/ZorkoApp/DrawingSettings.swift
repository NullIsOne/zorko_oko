import ZorkoGestures
import ZorkoProcessing

/// Цвет линии рисования.
public enum DrawingColor: String, Codable, CaseIterable, Sendable {
    case yellow
    case red
    case green
    case blue
    case white

    public var title: String {
        switch self {
        case .yellow: "Жёлтый"
        case .red: "Красный"
        case .green: "Зелёный"
        case .blue: "Голубой"
        case .white: "Белый"
        }
    }

    /// Красный, зелёный, синий 0…1.
    public var components: (red: Double, green: Double, blue: Double) {
        switch self {
        case .yellow: (1, 0.85, 0.2)
        case .red: (0.95, 0.25, 0.25)
        case .green: (0.3, 0.85, 0.4)
        case .blue: (0.3, 0.7, 1)
        case .white: (1, 1, 1)
        }
    }
}

/// Настройки рисования в воздухе (часть `GestureSettings`): цвет, толщина и отражение для собеседника.
public struct DrawingSettings: Codable, Equatable, Sendable {
    /// Толщина линии — доля высоты кадра.
    public static let widthRange: ClosedRange<Double> = 0.005 ... 0.03
    /// Задержка подъёма пера, с: столько перо ждёт пропавший или вышедший из зоны палец.
    public static let liftDelayRange: ClosedRange<Double> = 0.1 ... 1.5

    public var color = DrawingColor.yellow
    public var width = 0.012
    /// Рисунок отражается для собеседника: кадр камеры не зеркальный, и без отражения надпись у собеседника
    /// выходит задом наперёд, а с отражением линия уходит от пальца в зеркальную сторону. По умолчанию выключено
    /// (по проверке владельца 22.12): перо — строго у кончика пальца. Ключ новый: прежнее значение
    /// `readableForViewer` (по умолчанию было включено) не читается.
    public var mirroredForViewer = false
    public var liftDelay = AirPen.defaultLiftDelay

    public init() {}

    enum CodingKeys: String, CodingKey {
        case color, width, mirroredForViewer, liftDelay
    }

    /// Новые поля и незнакомый цвет читаются с умолчаниями.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DrawingSettings()
        let color = try container.decodeIfPresent(String.self, forKey: .color)
        self.color = color.flatMap(DrawingColor.init(rawValue:)) ?? defaults.color
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? defaults.width
        mirroredForViewer = try container.decodeIfPresent(Bool.self, forKey: .mirroredForViewer) ?? defaults.mirroredForViewer
        liftDelay = try container.decodeIfPresent(Double.self, forKey: .liftDelay) ?? defaults.liftDelay
    }

    /// Стиль для `AirCanvas`.
    public var style: AirCanvas.Style {
        let rgb = color.components
        return AirCanvas.Style(red: rgb.red, green: rgb.green, blue: rgb.blue,
                               width: min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound),
                               mirroredForViewer: mirroredForViewer)
    }

    /// Задержка подъёма пера в допустимых пределах.
    public var clampedLiftDelay: Double {
        min(max(liftDelay, Self.liftDelayRange.lowerBound), Self.liftDelayRange.upperBound)
    }
}
