import Foundation
import ZorkoCore

/// Форма руки: какие пальцы разогнуты и куда смотрят. Решается по углам в суставах и по отношениям длин
/// к размеру ладони, а не по абсолютным расстояниям: так форма не зависит от расстояния до камеры и наклона руки.
public struct HandShape: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// 👍: большой палец разогнут и смотрит вверх, остальные согнуты.
        case thumbsUp
        /// ✌️: разогнуты указательный и средний, большой прижат, ладонь к камере. Те же два пальца тыльной
        /// стороной к камере — счёт «2» (`.other`).
        case victory
        /// Открытая ладонь: четыре пальца разогнуты, большой — как угодно (Vision часто видит его прижатым).
        case openPalm
        case fist
        /// Только указательный (для рисования в 0.5b).
        case pointing
        case other
    }

    public var kind: Kind
    /// Разогнут ли палец, по `HandPose.Finger`.
    public var extended: [Bool]
    /// Сколько пальцев разогнуто, 0…5.
    public var count: Int { extended.filter { $0 }.count }

    public init(kind: Kind, extended: [Bool]) {
        self.kind = kind
        self.extended = extended
    }

    /// Сумма изгибов в средних суставах пальца (кроме большого) меньше этого — палец прямой, градусы.
    public static let straightFingerBend = 60.0
    /// Большой палец: сумма изгибов меньше этого — прямой, градусы.
    public static let straightThumbBend = 70.0
    /// Разогнутый палец от основания до кончика не короче этой доли ладони: палец, направленный в камеру,
    /// в проекции короткий, и его не угадать — считаем согнутым.
    public static let minimumFingerLength = 0.45
    /// Кончик большого пальца дальше этой доли ладони от основания указательного — он отставлен, а не прижат.
    public static let thumbSpread = 0.55
    /// Палец смотрит вверх, если отклонение от вертикали меньше этого, градусы.
    public static let upwardTolerance = 40.0
    /// Ладонь к камере, если `palmFacing` не меньше этого. На записях 22.12 у ✌️ ладонью 0,45…0,8, у руки ребром
    /// около 0, тыльной стороной (👍, кулак) — меньше нуля.
    public static let palmTowardCamera = 0.25
    /// Тыльной стороной к камере, если `palmFacing` не больше этого. Прижатый большой палец тогда закрыт
    /// ладонью, и Vision дорисовывает его отставленным (записи 22.12: тыльной стороной у «1» большой
    /// «разогнут» в 6 кадрах из 7, у ладони — почти никогда), поэтому при 1–3 разогнутых пальцах он
    /// не считается: счёт идёт с указательного, большой — пятым.
    public static let backTowardCamera = -0.15

    /// Насколько рука повёрнута к камере ладонью: площадь треугольника запястье — основание указательного —
    /// основание мизинца в квадратах ладони со знаком по руке (Vision `chirality`). Больше нуля — ладонью,
    /// меньше — тыльной стороной, около нуля — ребром; nil — рука неизвестна или точек нет. Знак не зависит
    /// от зеркала кадра: в зеркале Vision видит и называет другую руку.
    public static func palmFacing(_ hand: HandPose, aspect: Double) -> Double? {
        let wrist = hand[.wrist], index = hand[.indexMCP], little = hand[.littleMCP]
        let palm = hand.palmSize(aspect: aspect)
        guard hand.chirality != .unknown, wrist.isFound, index.isFound, little.isFound, palm > 0 else {
            return nil
        }
        // Ось y вверх.
        let toIndex = ((index.x - wrist.x) * aspect, wrist.y - index.y)
        let toLittle = ((little.x - wrist.x) * aspect, wrist.y - little.y)
        let area = (toIndex.0 * toLittle.1 - toIndex.1 * toLittle.0) / (palm * palm)
        return hand.chirality == .right ? area : -area
    }

    /// Форма по точкам; nil — не хватает точек (запястье или основание среднего пальца не найдены).
    /// `previous` — форма этой же руки в прошлом распознавании: палец (кроме большого), у которого Vision сейчас
    /// не нашёл какой-то сустав, остаётся каким был (запись 22.12 12:49: тыльной стороной у тройки через кадр терялась
    /// точка безымянного, и счёт мигал 3 ↔ 2). Без прошлой формы такой палец считается согнутым.
    public static func classify(_ hand: HandPose, aspect: Double, previous: HandShape? = nil) -> HandShape? {
        let palm = hand.palmSize(aspect: aspect)
        guard palm > 0 else {
            return nil
        }
        let geometry = Geometry(hand: hand, aspect: aspect, palm: palm)
        // Только когда сама ладонь видна (запястье, основания указательного и мизинца): потерян один сустав,
        // а не вся рука.
        let palmVisible = [HandPose.Joint.wrist, .indexMCP, .littleMCP].allSatisfy { hand[$0].isFound }
        var extended = HandPose.Finger.allCases.enumerated().map { index, finger in
            if let previous, palmVisible, finger != .thumb, geometry.points(finger) == nil {
                return previous.extended[index]
            }
            return finger == .thumb ? geometry.thumbExtended : geometry.fingerExtended(finger)
        }
        let facing = palmFacing(hand, aspect: aspect)
        let fingers = extended.dropFirst().filter { $0 }.count
        if let facing, facing <= backTowardCamera, (1 ... 3).contains(fingers) {
            extended[0] = false
        }
        return HandShape(kind: kind(extended: extended, geometry: geometry, palmFacing: facing), extended: extended)
    }
}

// MARK: - Private

private extension HandShape {
    /// Точки руки в одной мере по x и y (доли высоты кадра), ось y вверх.
    struct Geometry {
        let hand: HandPose
        let aspect: Double
        let palm: Double

        func point(_ joint: HandPose.Joint) -> CGPoint? {
            let point = hand[joint]
            return point.isFound ? CGPoint(x: point.x * aspect, y: -point.y) : nil
        }

        func points(_ finger: HandPose.Finger) -> [CGPoint]? {
            let points = finger.joints.compactMap(point)
            return points.count == 4 ? points : nil
        }

        /// Палец прямой (сумма изгибов в двух средних суставах мала), достаточно длинный и кончик дальше
        /// от запястья, чем средний сустав.
        func fingerExtended(_ finger: HandPose.Finger) -> Bool {
            guard let points = points(finger), let wrist = point(.wrist) else {
                return false
            }
            let bend = Self.bend(points[0], points[1], points[2]) + Self.bend(points[1], points[2], points[3])
            return bend < HandShape.straightFingerBend
                && Self.distance(points[0], points[3]) >= HandShape.minimumFingerLength * palm
                && Self.distance(wrist, points[3]) > Self.distance(wrist, points[1])
        }

        /// Большой палец прямой и отставлен от ладони.
        var thumbExtended: Bool {
            guard let points = points(.thumb), let indexBase = point(.indexMCP) else {
                return false
            }
            let bend = Self.bend(points[0], points[1], points[2]) + Self.bend(points[1], points[2], points[3])
            return bend < HandShape.straightThumbBend && Self.distance(points[3], indexBase) >= HandShape.thumbSpread * palm
        }

        /// Большой палец смотрит вверх: от основания к кончику почти вертикально и кончик выше остальных пальцев.
        var thumbPointsUp: Bool {
            guard let points = points(.thumb) else {
                return false
            }
            let others = HandPose.Joint.allCases.filter { $0.rawValue >= HandPose.Joint.indexMCP.rawValue }.compactMap(point)
            return Self.isUpward(from: points[0], to: points[3]) && others.allSatisfy { $0.y < points[3].y }
        }

        /// Изгиб в суставе `b`: угол между отрезками a→b и b→c, градусы (0 — прямо).
        static func bend(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
            let first = CGVector(dx: b.x - a.x, dy: b.y - a.y), second = CGVector(dx: c.x - b.x, dy: c.y - b.y)
            let lengths = hypot(first.dx, first.dy) * hypot(second.dx, second.dy)
            guard lengths > 0 else {
                return 0
            }
            let cosine = (first.dx * second.dx + first.dy * second.dy) / lengths
            return acos(min(max(cosine, -1), 1)) * 180 / .pi
        }

        static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
            hypot(a.x - b.x, a.y - b.y)
        }

        static func isUpward(from start: CGPoint, to end: CGPoint) -> Bool {
            let dx = end.x - start.x, dy = end.y - start.y
            guard dy > 0 else {
                return false
            }
            return atan2(abs(dx), dy) * 180 / .pi <= HandShape.upwardTolerance
        }
    }

    /// `palmFacing` nil (рука неизвестна) — ✌️ по пальцам, как без стороны.
    static func kind(extended: [Bool], geometry: Geometry, palmFacing: Double?) -> Kind {
        let thumb = extended[0]
        let fingers = Array(extended[1...])
        switch fingers {
        case [false, false, false, false]:
            if thumb {
                return geometry.thumbPointsUp ? .thumbsUp : .other
            }
            return .fist
        case [true, true, false, false]:
            let towardCamera = palmFacing.map { $0 >= palmTowardCamera } ?? true
            return thumb || !towardCamera ? .other : .victory
        case [true, false, false, false]:
            return thumb ? .other : .pointing
        case [true, true, true, true]:
            return .openPalm
        default:
            return .other
        }
    }
}
