import CoreVideo

/// Пул BGRA-буферов на IOSurface: такие кадры можно передать в расширение камеры без копирования,
/// а Metal и Core Image пишут в них напрямую.
public final class PixelBufferPool: @unchecked Sendable {
    public let width: Int
    public let height: Int
    private let pool: CVPixelBufferPool?

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            // Голограмма пишет в буфер шейдером Metal.
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                [kCVPixelBufferPoolMinimumBufferCountKey as String: 3] as CFDictionary,
                                attributes as CFDictionary, &pool)
        self.pool = pool
    }

    public func make() -> CVPixelBuffer? {
        guard let pool else {
            return nil
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }
}
