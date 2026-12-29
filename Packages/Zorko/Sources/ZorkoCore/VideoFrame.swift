import CoreMedia
import CoreVideo

/// Кадр от источника: BGRA, IOSurface. Обёртка нужна, чтобы передавать кадр между потоками в Swift 6.
/// Глубина и маска необязательны: их добавляют источник (Kinect) и распознавание (Vision),
/// только когда активный эффект их требует (`FrameRequirements`).
public struct VideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let time: CMTime
    /// Глубина в миллиметрах, совмещённая с кадром (Kinect).
    public var depth: DepthFrame?
    /// Маска людей, которых оставляем в кадре: OneComponent8, 255 — человек. Размер может отличаться от кадра.
    public var personMask: CVPixelBuffer?
    /// Глаза и рот самого крупного лица (Vision), если их просили эффекты.
    public var face: FaceFeatures?
    /// Руки (до двух) из последнего распознавания, если включены жесты.
    public var hands: [HandPose]
    /// Плечи, шея и нос из того же распознавания, что и руки.
    public var body: BodyAnchors?
    /// Мимика для аватара (с 0.8d; пока её никто не считает).
    public var avatarRig: AvatarRig?

    public init(pixelBuffer: CVPixelBuffer, time: CMTime = CMClockGetTime(CMClockGetHostTimeClock()),
                depth: DepthFrame? = nil, personMask: CVPixelBuffer? = nil, face: FaceFeatures? = nil,
                hands: [HandPose] = [], body: BodyAnchors? = nil) {
        self.pixelBuffer = pixelBuffer
        self.time = time
        self.depth = depth
        self.personMask = personMask
        self.face = face
        self.hands = hands
        self.body = body
    }

    public var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    public var height: Int { CVPixelBufferGetHeight(pixelBuffer) }
}

public enum CaptureState: Sendable, Equatable {
    case stopped
    /// Запуск или перезапуск потока; attempt считается с 1.
    case starting(attempt: Int)
    /// Кадры идут.
    case running
    /// Устройство не найдено или отключено: ждём, когда появится, и поднимаем сами.
    case waitingForDevice
    case failed(String)
}

/// Куда источник отдаёт кадры и состояние. Вызывается на потоке источника.
public struct CaptureHandler: Sendable {
    public let frame: @Sendable (VideoFrame) -> Void
    public let state: @Sendable (CaptureState) -> Void

    public init(frame: @escaping @Sendable (VideoFrame) -> Void,
                state: @escaping @Sendable (CaptureState) -> Void) {
        self.frame = frame
        self.state = state
    }
}
