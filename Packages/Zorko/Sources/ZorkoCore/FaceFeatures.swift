import CoreGraphics

/// Глаза и рот человека в кадре — для мягкой приватности: силуэт, стилизация и голограмма оставляют их видимыми.
/// Точки в долях кадра (0…1), начало — левый нижний угол (как у Vision и Core Image).
public struct FaceFeatures: Sendable, Equatable {
    public var leftEye: [CGPoint]
    public var rightEye: [CGPoint]
    /// Внешний контур губ.
    public var lips: [CGPoint]
    /// Видимость 0…1: глаза и рот плавно появляются и гаснут, а не мигают.
    public var opacity: Double

    public init(leftEye: [CGPoint], rightEye: [CGPoint], lips: [CGPoint], opacity: Double = 1) {
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.lips = lips
        self.opacity = opacity
    }
}

public extension FaceFeatures {
    /// Центр рта (среднее точек контура губ) в долях кадра, начало внизу слева; губ нет — nil.
    /// Отсюда идут волны голограммы и вылетают буквы субтитров.
    var mouthCenter: CGPoint? {
        guard !lips.isEmpty else {
            return nil
        }
        let sum = lips.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(lips.count), y: sum.y / CGFloat(lips.count))
    }
}
