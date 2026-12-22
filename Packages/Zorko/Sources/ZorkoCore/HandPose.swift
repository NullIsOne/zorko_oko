import CoreGraphics

/// Точка руки или тела: доли кадра (0…1, начало слева сверху, как видит превью) и уверенность Vision 0…1.
/// Уверенность 0 — точку не нашли.
public struct BodyPoint: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public var confidence: Double

    public init(x: Double, y: Double, confidence: Double = 1) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }

    public static let missing = BodyPoint(x: 0, y: 0, confidence: 0)

    public var isFound: Bool { confidence > 0 }
    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

/// Рука в кадре: 21 точка Vision (`VNHumanHandPoseObservation`), левая или правая, глубина ладони на Kinect.
/// Только числа: по ним распознаются жесты, они же пишутся в «Запись жестов для разбора».
public struct HandPose: Sendable, Equatable, Codable {
    /// Точки руки в порядке Vision: запястье, затем по 4 точки на палец от основания к кончику.
    public enum Joint: Int, CaseIterable, Sendable {
        case wrist
        case thumbCMC, thumbMP, thumbIP, thumbTip
        case indexMCP, indexPIP, indexDIP, indexTip
        case middleMCP, middlePIP, middleDIP, middleTip
        case ringMCP, ringPIP, ringDIP, ringTip
        case littleMCP, littlePIP, littleDIP, littleTip
    }

    public enum Finger: Int, CaseIterable, Sendable, Codable {
        case thumb, index, middle, ring, little

        /// Четыре точки пальца от основания к кончику.
        public var joints: [Joint] {
            (0 ..< 4).map { Joint(rawValue: 1 + rawValue * 4 + $0) ?? .wrist }
        }

        public var tip: Joint { joints[3] }
    }

    /// Какая это рука для самого человека (Vision `chirality`).
    public enum Chirality: String, Sendable, Codable {
        case left
        case right
        case unknown
    }

    /// 21 точка по `Joint`.
    public var points: [BodyPoint]
    /// Уверенность Vision во всей руке, 0…1.
    public var confidence: Double
    public var chirality: Chirality
    /// Глубина ладони, м (Kinect: медиана вокруг запястья и середины ладони); nil — нет глубины.
    public var depth: Double?

    public init(points: [BodyPoint], confidence: Double = 1, chirality: Chirality = .unknown, depth: Double? = nil) {
        precondition(points.count == Joint.allCases.count, "у руки 21 точка")
        self.points = points
        self.confidence = confidence
        self.chirality = chirality
        self.depth = depth
    }

    public subscript(joint: Joint) -> BodyPoint {
        get { points[joint.rawValue] }
        set { points[joint.rawValue] = newValue }
    }

    /// Середина ладони: среднее запястья и оснований указательного, среднего и мизинца.
    public var palmCenter: CGPoint {
        let joints: [Joint] = [.wrist, .indexMCP, .middleMCP, .littleMCP]
        let found = joints.map { self[$0] }.filter(\.isFound)
        guard !found.isEmpty else {
            return self[.wrist].cgPoint
        }
        return CGPoint(x: found.map(\.x).reduce(0, +) / Double(found.count),
                       y: found.map(\.y).reduce(0, +) / Double(found.count))
    }

    /// Размер ладони в долях высоты кадра: запястье — основание среднего пальца. Мера масштаба руки
    /// для порогов, которые не должны зависеть от расстояния до камеры.
    public func palmSize(aspect: Double) -> Double {
        let wrist = self[.wrist], middle = self[.middleMCP]
        guard wrist.isFound, middle.isFound else {
            return 0
        }
        return hypot((wrist.x - middle.x) * aspect, wrist.y - middle.y)
    }
}

/// Опорные точки тела (Vision `VNHumanBodyPoseObservation`): плечи, шея, нос — где тело и на какой оно глубине.
public struct BodyAnchors: Sendable, Equatable, Codable {
    public var leftShoulder: BodyPoint
    public var rightShoulder: BodyPoint
    public var neck: BodyPoint
    public var nose: BodyPoint
    /// Глубина тела, м (Kinect: медиана по торсу); nil — нет глубины.
    public var depth: Double?

    public init(leftShoulder: BodyPoint, rightShoulder: BodyPoint, neck: BodyPoint = .missing,
                nose: BodyPoint = .missing, depth: Double? = nil) {
        self.leftShoulder = leftShoulder
        self.rightShoulder = rightShoulder
        self.neck = neck
        self.nose = nose
        self.depth = depth
    }

    /// Ширина плеч в долях ширины кадра; 0 — плеч не нашли.
    public var shoulderWidth: Double {
        guard leftShoulder.isFound, rightShoulder.isFound else {
            return 0
        }
        return abs(leftShoulder.x - rightShoulder.x)
    }

    /// Середина плеч (или шея, если одного плеча нет).
    public var center: CGPoint? {
        if leftShoulder.isFound, rightShoulder.isFound {
            return CGPoint(x: (leftShoulder.x + rightShoulder.x) / 2, y: (leftShoulder.y + rightShoulder.y) / 2)
        }
        return neck.isFound ? neck.cgPoint : nil
    }

    /// Торс по плечам: от линии плеч вниз на 0,8 ширины плеч (доли кадра). Если Vision нашёл одно плечо
    /// (вторую половину закрыла рука), ширина — вдвое от плеча до шеи. nil — плеч нет.
    public var torso: CGRect? {
        var left = leftShoulder, right = rightShoulder
        if !left.isFound, right.isFound, neck.isFound {
            left = BodyPoint(x: 2 * neck.x - right.x, y: right.y, confidence: right.confidence)
        } else if !right.isFound, left.isFound, neck.isFound {
            right = BodyPoint(x: 2 * neck.x - left.x, y: left.y, confidence: left.confidence)
        }
        guard left.isFound, right.isFound, abs(left.x - right.x) > 0 else {
            return nil
        }
        let width = abs(left.x - right.x)
        return CGRect(x: min(left.x, right.x), y: max(left.y, right.y), width: width, height: width * 0.8)
    }
}

/// Руки и тело одного распознавания.
public struct HandsObservation: Sendable, Equatable, Codable {
    /// Время кадра (часы анализатора, как `systemUptime`), с.
    public var time: Double
    public var hands: [HandPose]
    public var body: BodyAnchors?
    /// Ширина к высоте кадра — чтобы расстояния по x и y сравнивались в одной мере.
    public var aspect: Double

    public init(time: Double, hands: [HandPose], body: BodyAnchors?, aspect: Double) {
        self.time = time
        self.hands = hands
        self.body = body
        self.aspect = aspect
    }
}
