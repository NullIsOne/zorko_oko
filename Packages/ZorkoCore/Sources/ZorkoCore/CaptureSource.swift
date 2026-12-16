import CoreMedia
import CoreVideo

/// Кадр от источника: BGRA, IOSurface. Обёртка нужна, чтобы передавать кадр между потоками в Swift 6.
public struct VideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let time: CMTime

    public init(pixelBuffer: CVPixelBuffer, time: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        self.pixelBuffer = pixelBuffer
        self.time = time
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

public protocol CaptureSource: AnyObject, Sendable {
    func start(handler: CaptureHandler)
    func stop()
}

import ZorkoShared

public extension FrameRenderer {
    func render(_ frame: VideoFrame, to format: OutputFormat) -> VideoFrame? {
        render(frame.pixelBuffer, to: format).map { VideoFrame(pixelBuffer: $0, time: frame.time) }
    }
}
