import CoreGraphics
import ZorkoCore

/// Жест, на который назначается действие.
public enum Gesture: String, Sendable, Codable, CaseIterable, Hashable {
    case thumbsUp
    case victory
    /// Сердечко двумя руками: кончики больших и указательных пальцев сведены.
    case heart
    /// Счёт на пальцах, 1…10.
    case count
    /// Свайп раскрытой ладонью влево или вправо — как видит пользователь (кадр камеры не зеркальный).
    case swipeLeft
    case swipeRight
}

/// Распознанный жест: что, сколько пальцев (для счёта) и где.
public struct GestureCandidate: Sendable, Equatable, Codable {
    public var gesture: Gesture
    /// Число пальцев для `.count`, иначе nil.
    public var count: Int?
    /// Где жест (доли кадра, начало слева сверху): у одной руки — ладонь, у двух — между ними.
    public var position: CGPoint
    /// У 👍: согнутые пальцы левее запястья в кадре — эмодзи 👍 рисуется отражённым, чтобы совпасть с рукой.
    /// nil — не 👍 или записи до этого поля.
    public var knucklesLeft: Bool?

    public init(gesture: Gesture, count: Int? = nil, position: CGPoint, knucklesLeft: Bool? = nil) {
        self.gesture = gesture
        self.count = count
        self.position = position
        self.knucklesLeft = knucklesLeft
    }

    /// Тот же жест (и то же число пальцев), где бы ни была рука.
    public func isSame(as other: GestureCandidate?) -> Bool {
        other.map { $0.gesture == gesture && $0.count == count } ?? false
    }

    /// «👍», «✌️», «3» — для журнала и превью.
    public var label: String {
        switch gesture {
        case .thumbsUp: "👍"
        case .victory: "✌️"
        case .heart: "🫶"
        case .count: "\(count ?? 0)"
        case .swipeLeft: "⬅️"
        case .swipeRight: "➡️"
        }
    }
}

/// Сработавший жест.
public struct GestureEvent: Sendable, Equatable, Codable {
    public var candidate: GestureCandidate
    /// Время срабатывания (часы анализатора), с.
    public var time: Double

    public init(candidate: GestureCandidate, time: Double) {
        self.candidate = candidate
        self.time = time
    }
}

/// Почему жест не сработал.
public enum GestureBlock: Sendable, Hashable, Codable {
    /// Рука вне активной зоны.
    case outOfZone(ZoneReason)
    /// Поза держалась меньше времени удержания.
    case notHeld
    /// Рука слишком мала в кадре (далеко от камеры) или Vision в ней не уверен.
    case handTooSmall
    /// Тот же жест только что сработал: пауза.
    case cooldown
    /// Рука движется: поза не стоит на месте (например, ладонь на свайпе — не «5»).
    case moving

    /// Для журнала и превью.
    public var label: String {
        switch self {
        case .outOfZone(.notForward): "вне зоны: рука не вынесена вперёд"
        case .outOfZone(.notOwnHand): "вне зоны: не своя рука"
        case .outOfZone(.noDepth): "вне зоны: нет глубины ладони"
        case .outOfZone(.noBody): "вне зоны: не видно тела"
        case .notHeld: "не удержан"
        case .handTooSmall: "рука мала"
        case .cooldown: "пауза после прошлого"
        case .moving: "рука движется"
        }
    }
}

/// Жест, который почти сработал: поза была, но её отсекли.
public struct GestureRejection: Sendable, Equatable, Codable {
    public var candidate: GestureCandidate
    public var reason: GestureBlock
    /// Сколько держалась поза, с.
    public var duration: Double
    public var time: Double

    public init(candidate: GestureCandidate, reason: GestureBlock, duration: Double, time: Double) {
        self.candidate = candidate
        self.reason = reason
        self.duration = duration
        self.time = time
    }
}
