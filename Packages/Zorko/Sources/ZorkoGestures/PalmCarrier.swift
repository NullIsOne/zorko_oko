import CoreGraphics
import Foundation
import ZorkoCore

/// Предмет на ладони после появления «прилипает» к руке и следует за ней — горизонтальная ладонь нужна только
/// для появления. Наклон ладони, другой ракурс и кадры, где Vision потерял точки, предмет не убирают.
///
/// - Рука с предметом — ближайшая в зоне к месту предмета, не дальше `followDistance`; место сглаживается
///   (`smoothing`), размер остаётся с появления.
/// - Руки с предметом нет в зоне дольше `lossTime` — предмет убран. На записи 18:22 Vision терял поднятую ладонь
///   до 0,83 с подряд, пока её держали.
/// - Рука сжалась в кулак (`crushFrames` распознаваний подряд) — предмет раздавлен.
struct PalmCarrier: Sendable {
    /// Что стало с предметом в этом шаге.
    enum Outcome: Sendable, Equatable {
        /// Предмета нет.
        case empty
        /// Предмет на руке; `hand` — её номер в списке рук, nil — в этом кадре руку не нашли.
        case carried(hand: Int?)
        /// Руки нет дольше `lossTime`: предмет убран.
        case dropped
        /// Рука сжалась в кулак: предмет раздавлен здесь.
        case crushed(GestureCandidate)
    }

    /// Руки с предметом нет дольше этого — предмет убран, с.
    static let lossTime = 0.9
    /// Рука не дальше этого от места предмета (доли высоты кадра) — та, что держит предмет.
    static let followDistance = 0.3
    /// Доля нового места руки в месте предмета за кадр.
    static let smoothing = 0.5
    /// Кулак столько распознаваний подряд — предмет раздавлен.
    static let crushFrames = 2

    private(set) var item: GestureCandidate?
    private var lastSeen = 0.0
    private var fistFrames = 0

    /// Предмет появился: прилипает к руке на месте `candidate`.
    mutating func attach(_ candidate: GestureCandidate, time: Double) {
        item = candidate
        lastSeen = time
        fistFrames = 0
    }

    mutating func release() {
        item = nil
        fistFrames = 0
    }

    /// Шаг: найти руку с предметом, подвинуть предмет за ней, убрать или раздавить.
    mutating func follow(_ hands: [HandReading], time: Double, aspect: Double) -> Outcome {
        guard var current = item else {
            return .empty
        }
        let nearest = hands.indices
            .filter { hands[$0].zone.isInside && hands[$0].pose.hasPalm }
            .map { ($0, hands[$0].pose.palmCenter.distance(to: current.position, aspect: aspect)) }
            .min { $0.1 < $1.1 }
        guard let (index, distance) = nearest, distance <= Self.followDistance else {
            if time - lastSeen > Self.lossTime {
                release()
                return .dropped
            }
            return .carried(hand: nil)
        }
        lastSeen = time
        let palm = hands[index].pose.palmCenter
        current.position = CGPoint(x: current.position.x + (palm.x - current.position.x) * Self.smoothing,
                                   y: current.position.y + (palm.y - current.position.y) * Self.smoothing)
        item = current
        if let shape = hands[index].shape {
            fistFrames = shape.kind == .fist ? fistFrames + 1 : 0
        }
        if fistFrames >= Self.crushFrames {
            release()
            return .crushed(current)
        }
        return .carried(hand: index)
    }
}
