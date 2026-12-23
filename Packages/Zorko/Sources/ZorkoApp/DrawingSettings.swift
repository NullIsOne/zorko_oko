import ZorkoGestures
import ZorkoProcessing

/// Настройки рисования в воздухе (часть `GestureSettings`): цвет, толщина и отражение для собеседника.
public struct DrawingSettings: Codable, Equatable, Sendable {
    /// Толщина линии — доля высоты кадра.
    public static let widthRange: ClosedRange<Double> = 0.005 ... 0.03
    /// Задержка подъёма пера, с: столько перо ждёт пропавший или вышедший из зоны палец.
    public static let liftDelayRange: ClosedRange<Double> = 0.1 ... 1.5

    /// Жёлтый: виден и на светлом, и на тёмном фоне.
    public static let defaultColor = OverlayColor(red: 1, green: 0.85, blue: 0.2)

    /// Цвет линии: любой (до 0.6 — один из пяти, хранился именем).
    public var color = DrawingSettings.defaultColor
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

    /// Новые поля и незнакомый цвет читаются с умолчаниями; цвет по имени (до 0.6) — тем же цветом.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DrawingSettings()
        if let color = try? container.decodeIfPresent(OverlayColor.self, forKey: .color) {
            self.color = color
        } else {
            let name = try? container.decodeIfPresent(String.self, forKey: .color)
            color = name.flatMap { Self.namedColors[$0] } ?? defaults.color
        }
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? defaults.width
        mirroredForViewer = try container.decodeIfPresent(Bool.self, forKey: .mirroredForViewer) ?? defaults.mirroredForViewer
        liftDelay = try container.decodeIfPresent(Double.self, forKey: .liftDelay) ?? defaults.liftDelay
    }

    /// Стиль для `AirCanvas`.
    public var style: AirCanvas.Style {
        AirCanvas.Style(red: Self.clamp(color.red), green: Self.clamp(color.green), blue: Self.clamp(color.blue),
                        width: min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound),
                        mirroredForViewer: mirroredForViewer)
    }

    /// Задержка подъёма пера в допустимых пределах.
    public var clampedLiftDelay: Double {
        min(max(liftDelay, Self.liftDelayRange.lowerBound), Self.liftDelayRange.upperBound)
    }
}

// MARK: - Private

private extension DrawingSettings {
    /// Цвета до 0.6 по имени: те же оттенки, что рисовались раньше.
    static let namedColors: [String: OverlayColor] = [
        "yellow": defaultColor,
        "red": OverlayColor(red: 0.95, green: 0.25, blue: 0.25),
        "green": OverlayColor(red: 0.3, green: 0.85, blue: 0.4),
        "blue": OverlayColor(red: 0.3, green: 0.7, blue: 1),
        "white": .white
    ]

    static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}
