import CoreGraphics

/// Мимика и поворот головы для аватара — общие для 2D и 3D. Считает `AvatarRigTrack` из ZorkoVision.
/// Координаты в долях кадра (0…1), начало — левый нижний угол (как у `FaceFeatures`). «Левый» и «правый» — стороны
/// кадра, а не человека.
public struct AvatarRig: Sendable, Equatable {
    /// Поза головы без мимики.
    public struct Pose: Sendable, Equatable {
        /// Рамка лица.
        public var faceRect: CGRect
        /// Наклон против часовой стрелки, радианы.
        public var roll: Double

        public init(faceRect: CGRect, roll: Double) {
            self.faceRect = faceRect
            self.roll = roll
        }
    }

    /// Рамка лица.
    public var faceRect: CGRect
    /// Открытость глаз 0…1.
    public var leftEyeOpen: Double
    public var rightEyeOpen: Double
    /// Взгляд −1…1 по каждой оси: 0 — прямо, плюс — вправо и вверх в кадре.
    public var gaze: CGPoint
    /// Открытость рта 0…1.
    public var mouthOpen: Double
    /// Подъём бровей −1…1: 0 — спокойно.
    public var browRaise: Double
    /// Поворот головы, радианы: наклон против часовой стрелки в кадре.
    public var roll: Double
    /// Нос смотрит в правую сторону кадра.
    public var yaw: Double
    /// Нос смотрит вверх.
    public var pitch: Double
    /// Видимость 0…1: аватар плавно появляется и гаснет вместе с лицом.
    public var opacity: Double
    /// Сильно сглаженная поза головы: по ней ставится шея, чтобы аватар с телом не качало. nil — ещё не посчитана,
    /// берётся поза головы.
    public var slowPose: Pose?

    public var pose: Pose { Pose(faceRect: faceRect, roll: roll) }

    public init(faceRect: CGRect, leftEyeOpen: Double = 1, rightEyeOpen: Double = 1, gaze: CGPoint = .zero,
                mouthOpen: Double = 0, browRaise: Double = 0, roll: Double = 0, yaw: Double = 0, pitch: Double = 0,
                opacity: Double = 1, slowPose: Pose? = nil) {
        self.faceRect = faceRect
        self.leftEyeOpen = leftEyeOpen
        self.rightEyeOpen = rightEyeOpen
        self.gaze = gaze
        self.mouthOpen = mouthOpen
        self.browRaise = browRaise
        self.roll = roll
        self.yaw = yaw
        self.pitch = pitch
        self.opacity = opacity
        self.slowPose = slowPose
    }
}
