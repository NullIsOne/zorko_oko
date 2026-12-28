import CoreGraphics
import Foundation
import ZorkoCore

/// Камера, по которой видна поза. Эталон у каждой свой: стоят они по-разному.
public enum PostureSource: Hashable, Sendable, Codable {
    case kinect
    case camera(id: String)

    /// Ключ эталона в настройках.
    public var key: String {
        switch self {
        case .kinect: "kinect"
        case let .camera(id): "camera:\(id)"
        }
    }
}

/// Где голова: с глубиной — в сантиметрах, без неё — по рамке лица.
public enum PosturePosition: Equatable, Sendable, Codable {
    /// Kinect: высота над осью камеры (вверх — плюс) и расстояние до камеры, см.
    case depth(height: Double, distance: Double)
    /// Вебка: центр лица по вертикали (0 — низ кадра, 1 — верх) и высота лица, в долях высоты кадра.
    case face(center: Double, size: Double)
}

/// Насколько голова ушла от эталона. Kinect — сантиметры, вебка — доли высоты лица в эталоне.
public struct PostureDeviation: Equatable, Sendable {
    /// Опустилась (плюс — ниже эталона).
    public var drop: Double
    /// Подалась к камере (плюс — ближе; у вебки — насколько лицо крупнее).
    public var closer: Double

    public init(drop: Double, closer: Double) {
        self.drop = drop
        self.closer = closer
    }
}

/// Поза в один момент.
public struct PostureSample: Equatable, Sendable, Codable {
    /// Часы анализатора (`systemUptime`), с.
    public var time: TimeInterval
    public var source: PostureSource
    public var position: PosturePosition

    public init(time: TimeInterval, source: PostureSource, position: PosturePosition) {
        self.time = time
        self.source = source
        self.position = position
    }
}

/// «Как сижу ровно» — с чем сравнивается поза.
public struct PostureReference: Equatable, Sendable, Codable {
    public var position: PosturePosition
    public var created: Date

    public init(position: PosturePosition, created: Date = Date()) {
        self.position = position
        self.created = created
    }
}

public extension PosturePosition {
    /// Отклонение от эталона; nil — эталон снят другим способом (глубина против рамки лица).
    func deviation(from reference: PosturePosition) -> PostureDeviation? {
        switch (self, reference) {
        case let (.depth(height, distance), .depth(referenceHeight, referenceDistance)):
            PostureDeviation(drop: referenceHeight - height, closer: referenceDistance - distance)
        case let (.face(center, size), .face(referenceCenter, referenceSize)) where referenceSize > 0:
            PostureDeviation(drop: (referenceCenter - center) / referenceSize, closer: size / referenceSize - 1)
        default:
            nil
        }
    }

    /// Медиана по каждому числу: одиночный промах Vision её не сдвигает. Берутся положения того же вида,
    /// что последнее; nil — положений нет.
    static func median(_ positions: [PosturePosition]) -> PosturePosition? {
        switch positions.last {
        case .depth:
            let pairs = positions.compactMap { position -> (Double, Double)? in
                guard case let .depth(height, distance) = position else {
                    return nil
                }
                return (height, distance)
            }
            return .depth(height: middle(pairs.map(\.0)), distance: middle(pairs.map(\.1)))
        case .face:
            let pairs = positions.compactMap { position -> (Double, Double)? in
                guard case let .face(center, size) = position else {
                    return nil
                }
                return (center, size)
            }
            return .face(center: middle(pairs.map(\.0)), size: middle(pairs.map(\.1)))
        case nil:
            return nil
        }
    }

    /// Положение головы на кадре. `face` — рамка лица в долях кадра (как у Vision, начало внизу слева).
    /// С Kinect нужна глубина: нет её (голова ближе ~50 см или поток ещё не пошёл) — nil.
    static func measure(face: CGRect, frameSize: CGSize, depth: DepthFrame?, source: PostureSource) -> PosturePosition? {
        guard face.height > 0, frameSize.width > 0, frameSize.height > 0 else {
            return nil
        }
        guard source == .kinect else {
            return .face(center: face.midY, size: face.height)
        }
        // Середина рамки без краёв: по краям в неё попадает фон.
        let inner = face.insetBy(dx: face.width / 4, dy: face.height / 4)
        let flipped = CGRect(x: inner.minX, y: 1 - inner.maxY, width: inner.width, height: inner.height)
        guard let meters = depth?.medianMeters(in: flipped) else {
            return nil
        }
        let halfWidth = tan(HeadTracker.horizontalFieldOfView / 2 * .pi / 180)
        let halfHeight = halfWidth * frameSize.height / frameSize.width
        let distance = meters * 100
        return .depth(height: (face.midY - 0.5) * 2 * halfHeight * distance, distance: distance)
    }
}

// MARK: - Private

private extension PosturePosition {
    static func middle(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let index = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[index - 1] + sorted[index]) / 2 : sorted[index]
    }
}
