import CoreVideo
import ZorkoCore

/// Синтетические BGRA-кадры для тестов.
public enum SyntheticFrames {
    public struct TestError: Error {}

    /// Левая половина красная, правая синяя; верхние и нижние `border` строк — зелёные
    /// (их должно срезать кадрирование 4:3 → 16:9).
    public static func bars(width: Int, height: Int, border: Int = 0) throws -> CVPixelBuffer {
        try make(width: width, height: height) { x, y in
            if y < border || y >= height - border {
                return (0, 255, 0)
            }
            return x < width / 2 ? (255, 0, 0) : (0, 0, 255)
        }
    }

    /// Кадр, цвет каждого пикселя которого задаёт `color(x, y) -> (r, g, b)`.
    public static func make(width: Int, height: Int,
                            color: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CVPixelBuffer {
        guard let buffer = PixelBufferPool(width: width, height: height).make() else {
            throw TestError()
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let raw = CVPixelBufferGetBaseAddress(buffer) else {
            throw TestError()
        }
        let base = raw.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let pixel = base + y * rowBytes + x * 4
                let (r, g, b) = color(x, y)
                pixel[0] = b
                pixel[1] = g
                pixel[2] = r
                pixel[3] = 255
            }
        }
        return buffer
    }

    /// [r, g, b] пикселя.
    public static func pixel(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) throws -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(buffer) else {
            throw TestError()
        }
        let pixel = raw.assumingMemoryBound(to: UInt8.self) + y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
        return [pixel[2], pixel[1], pixel[0]]
    }
}
