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
    /// «Бургер в руках»: две ладони друг напротив друга с зазором — между ними 🍔, пока поза держится.
    case burger
    /// «Что-то на ладошке»: ладонь вверх, параллельно полу — над ней выбранный эмодзи или картинка.
    case palmItem
    /// Хлопок ладонями: руки быстро сошлись и разошлись (с микрофоном — и громкий пик звука).
    case clap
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
    /// Размер для того, что держится в кадре (доли высоты кадра): у бургера — расстояние между ладонями,
    /// у предмета на ладони — размер ладони. nil — у остальных жестов.
    public var size: Double?

    public init(gesture: Gesture, count: Int? = nil, position: CGPoint, knucklesLeft: Bool? = nil, size: Double? = nil) {
        self.gesture = gesture
        self.count = count
        self.position = position
        self.knucklesLeft = knucklesLeft
        self.size = size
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
        case .burger: "🍔"
        case .palmItem: "🫴"
        case .clap: "👏"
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
    /// Ладонь вверх тыльной стороной. Распознавание этот отказ больше не выдаёт (сторону ладони не смотрим);
    /// случай оставлен, чтобы читались прежние записи.
    case backUp
    /// Ладонь наклонена: для «предмета на ладони» она должна лежать параллельно полу.
    case tilted
    /// Руки сошлись, но медленно — не хлопок.
    case slowClap
    /// Руки сошлись и не разошлись — не хлопок (сложили ладони).
    case notApart
    /// Микрофон работает, а пика звука у касания нет.
    case noClapSound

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
        case .backUp: "тыльная сторона вверх"
        case .tilted: "ладонь наклонена"
        case .slowClap: "сошлись медленно"
        case .notApart: "ладони не разошлись"
        case .noClapSound: "нет звука хлопка"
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
