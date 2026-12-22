import CoreGraphics
import Foundation
import ZorkoCore

/// Лежит ладонь или стоит — одна проверка для «предмета на ладони» и для счёта: лежит — только предмет, стоит —
/// только цифра, не понять — ни то, ни другое (такой кадр удержание не продолжает и не рвёт).
///
/// Направление руки — от запястья к кончику среднего пальца (если он разогнут) или к его основанию.
/// - С глубиной Kinect (ладони и кончиков) — в пространстве: каждая точка переводится в метры по своей глубине, так
///   и пальцы к камере видны лежащими, и перспектива внизу кадра не наклоняет ладонь. Глубина кончиков дальше
///   ладони больше чем на `maximumDepthSpread` — промах мимо пальцев в стену (на записи 17:03 до 2,5 м); тогда
///   глубину не берём: с ней стоящая ладонь выходила лежащей и давала предмет вместо «5».
/// - Без глубины — в кадре. Если ладонь в кадре сжата вдоль пальцев (длина меньше `minimumForeshortening`
///   ширины костяшек), пальцы направлены к камере или от неё, и по кадру не понять — `unknown`.
///
/// Лежит — направление не круче `lyingLimit` к горизонтали; стоит — пальцы вверх круче `standingLimit`.
///
/// Если Kinect дал глубину у запястья и костяшек указательного и мизинца (`HandPose.palmPlane`), решает плоскость
/// ладони — один вектор, нормаль: не дальше `planeLyingLimit` от вертикали — лежит (сторона руки и «ладонь или
/// тыльная» не важны); не ближе `planeStandingLimit` — ладонь вертикальна, и дальше решает направление пальцев:
/// вверх — стоит, вбок — `sideways`. Нормаль меряется от вертикали кадра камеры, а Kinect над монитором смотрит
/// чуть вниз, поэтому горизонтальная ладонь даёт 15–30°. Плоскость с точками, разошедшимися по глубине больше
/// `maximumPlaneSpread`, или со слишком короткими сторонами — промах, тогда решают направление и кадр, как без неё.
public enum PalmOrientation: Sendable, Equatable {
    case lying
    case standing
    /// Ладонь вертикальна (по плоскости), пальцы вбок: ни предмет, ни цифра.
    case sideways
    /// Между лежит и стоит.
    case tilted
    /// Не понять: точек мало или пальцы к камере без глубины.
    case unknown

    /// Лежит, если направление не круче этого к горизонтали, градусы. На записи 17:03 ладонь вверх в неудобном
    /// повороте уходила до 42°.
    public static let lyingLimit = 45.0
    /// Стоит, если пальцы вверх круче этого, градусы. Засчитанные цифры на записях — круче 63°.
    public static let standingLimit = 55.0
    /// Кончики дальше ладони не больше чем на столько, м: рука короче.
    public static let maximumDepthSpread = 0.25
    /// Длина ладони в кадре к ширине костяшек меньше этого — ладонь сжата вдоль пальцев.
    public static let minimumForeshortening = 0.6
    /// Нормаль ладони не дальше этого от вертикали — лежит, градусы.
    public static let planeLyingLimit = 40.0
    /// Нормаль не ближе этого к вертикали — ладонь вертикальна, градусы. Пальцы вверх круче `standingLimit`
    /// дают нормаль не ближе того же угла, так что стоящую ладонь плоскость не отбрасывает.
    public static let planeStandingLimit = 55.0
    /// Запястье и костяшки по глубине расходятся не больше чем на столько, м: ладонь короче.
    public static let maximumPlaneSpread = 0.15
    /// Стороны треугольника запястье — костяшки не короче этого, м: иначе нормаль — шум.
    static let minimumPlaneSide = 0.025
    /// Высота кадра Kinect в метрах на метр глубины (вертикальный угол обзора ~48,6°).
    static let frameHeightPerMeter = 0.9

    public var isClear: Bool { self == .lying || self == .standing || self == .sideways }

    public static func of(_ hand: HandReading, aspect: Double) -> PalmOrientation {
        let elevation = elevation(hand, aspect: aspect)
        if let tilt = normalTilt(hand.pose, aspect: aspect) {
            return byPlane(tilt: tilt, spatial: spatialElevation(hand, aspect: aspect), elevation: elevation)
        }
        guard let elevation else {
            return .unknown
        }
        if abs(elevation) <= lyingLimit {
            return .lying
        }
        return elevation >= standingLimit ? .standing : .tilted
    }

    /// Угол нормали плоскости ладони к вертикали кадра, градусы (0 — ладонь горизонтальна, 90 — вертикальна).
    /// nil — глубины в трёх точках нет или она промахнулась.
    public static func normalTilt(_ pose: HandPose, aspect: Double) -> Double? {
        let wrist = pose[.wrist], index = pose[.indexMCP], little = pose[.littleMCP]
        guard let plane = pose.palmPlane, wrist.isFound, index.isFound, little.isFound,
              let wristDepth = plane.wrist, let indexDepth = plane.indexKnuckle, let littleDepth = plane.littleKnuckle,
              min(wristDepth, indexDepth, littleDepth) > 0,
              max(wristDepth, indexDepth, littleDepth) - min(wristDepth, indexDepth, littleDepth) <= maximumPlaneSpread
        else {
            return nil
        }
        let origin = point(wrist, depth: wristDepth, aspect: aspect)
        let first = point(index, depth: indexDepth, aspect: aspect), second = point(little, depth: littleDepth, aspect: aspect)
        let edgeA = (first.x - origin.x, first.y - origin.y, first.z - origin.z)
        let edgeB = (second.x - origin.x, second.y - origin.y, second.z - origin.z)
        let edgeC = (second.x - first.x, second.y - first.y, second.z - first.z)
        let sides = [edgeA, edgeB, edgeC].map { sqrt($0.0 * $0.0 + $0.1 * $0.1 + $0.2 * $0.2) }
        guard sides.allSatisfy({ $0 >= minimumPlaneSide }) else {
            return nil
        }
        let normal = (edgeA.1 * edgeB.2 - edgeA.2 * edgeB.1, edgeA.2 * edgeB.0 - edgeA.0 * edgeB.2,
                      edgeA.0 * edgeB.1 - edgeA.1 * edgeB.0)
        let length = sqrt(normal.0 * normal.0 + normal.1 * normal.1 + normal.2 * normal.2)
        guard length > 0 else {
            return nil
        }
        return acos(min(abs(normal.1) / length, 1)) * 180 / .pi
    }

    /// Угол руки к горизонтали, градусы: + — пальцы вверх, − — вниз. nil — не понять.
    public static func elevation(_ hand: HandReading, aspect: Double) -> Double? {
        if let spatial = spatialElevation(hand, aspect: aspect) {
            return spatial
        }
        let pose = hand.pose
        let wrist = pose[.wrist]
        let target = hand.shape?.extended[2] == true && pose[.middleTip].isFound ? pose[.middleTip] : pose[.middleMCP]
        guard wrist.isFound, target.isFound else {
            return nil
        }
        let index = pose[.indexMCP], little = pose[.littleMCP], knuckle = pose[.middleMCP]
        guard index.isFound, little.isFound, knuckle.isFound else {
            return nil
        }
        let width = index.cgPoint.distance(to: little.cgPoint, aspect: aspect)
        let length = knuckle.cgPoint.distance(to: wrist.cgPoint, aspect: aspect)
        guard width > 0, length / width >= minimumForeshortening else {
            return nil
        }
        return atan2(wrist.y - target.y, abs(target.x - wrist.x) * aspect) * 180 / .pi
    }
}

// MARK: - Private

private extension PalmOrientation {
    /// По плоскости: лежит, вертикальна (стоит или пальцы вбок) или между. Плоскость лежит, а пальцы по глубине
    /// кончиков явно вверх — точки разошлись, не понять. Направление по кадру тут не спорит с плоскостью: ладонь
    /// под камерой пальцами от себя в кадре смотрит пальцами вверх.
    static func byPlane(tilt: Double, spatial: Double?, elevation: Double?) -> PalmOrientation {
        if tilt <= planeLyingLimit {
            return (spatial ?? 0) >= standingLimit ? .unknown : .lying
        }
        guard tilt >= planeStandingLimit else {
            return .tilted
        }
        guard let elevation else {
            return .unknown
        }
        if elevation >= standingLimit {
            return .standing
        }
        return abs(elevation) <= lyingLimit ? .sideways : .tilted
    }

    /// Угол руки к горизонтали в пространстве по глубине ладони и кончиков; nil — пальцы не разогнуты или
    /// глубины нет (или она промахнулась в стену).
    static func spatialElevation(_ hand: HandReading, aspect: Double) -> Double? {
        let pose = hand.pose
        let wrist = pose[.wrist], target = pose[.middleTip]
        guard hand.shape?.extended[2] == true, wrist.isFound, target.isFound, let depth = pose.depth,
              let tipDepth = pose.tipDepth, depth > 0, tipDepth > 0, abs(depth - tipDepth) <= maximumDepthSpread else {
            return nil
        }
        let from = point(wrist, depth: depth, aspect: aspect), to = point(target, depth: tipDepth, aspect: aspect)
        return atan2(from.y - to.y, hypot(to.x - from.x, to.z - from.z)) * 180 / .pi
    }

    /// Точка кадра на глубине `depth` → метры (y вниз, как в кадре).
    static func point(_ point: BodyPoint, depth: Double, aspect: Double) -> (x: Double, y: Double, z: Double) {
        let height = depth * frameHeightPerMeter
        return ((point.x - 0.5) * aspect * height, (point.y - 0.5) * height, depth)
    }
}
