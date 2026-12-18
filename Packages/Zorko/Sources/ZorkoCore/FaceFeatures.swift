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
