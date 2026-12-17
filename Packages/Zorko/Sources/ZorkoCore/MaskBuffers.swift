import CoreVideo

/// Маски — OneComponent8 на IOSurface: 255 — человек (оставляем), 0 — фон. Такой буфер читает и Core Image,
/// и процессор.
public enum MaskBuffers {
    public static func make(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_OneComponent8,
                            attributes as CFDictionary, &buffer)
        return buffer
    }

    /// Маска из байтов по строкам (`width * height`).
    public static func make(width: Int, height: Int, bytes: [UInt8]) -> CVPixelBuffer? {
        guard let buffer = make(width: width, height: height) else {
            return nil
        }
        return write(bytes, to: buffer)
    }

    /// Записать байты маски по строкам в готовый буфер того же размера.
    public static func write(_ bytes: [UInt8], to buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard bytes.count == width * height else {
            return nil
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        bytes.withUnsafeBytes { source in
            for y in 0 ..< height {
                guard let sourceRow = source.baseAddress?.advanced(by: y * width) else {
                    continue
                }
                (base + y * rowBytes).copyMemory(from: sourceRow, byteCount: width)
            }
        }
        return buffer
    }

    /// Байты маски по строкам, без выравнивания.
    public static func bytes(of buffer: CVPixelBuffer) -> [UInt8] {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return [UInt8](repeating: 0, count: width * height)
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        // Без обнуления: в отладочной сборке `Array(repeating:)` идёт поэлементно.
        return [UInt8](unsafeUninitializedCapacity: width * height) { destination, count in
            for y in 0 ..< height {
                destination.baseAddress?.advanced(by: y * width).update(
                    from: base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self), count: width)
            }
            count = width * height
        }
    }
}

/// Пул масок одного размера: Core Image кэширует текстуры по IOSurface, и новый буфер на каждый кадр
/// заставлял бы его загружать маску заново.
public final class MaskBufferPool: @unchecked Sendable {
    public let width: Int
    public let height: Int
    private let pool: CVPixelBufferPool?

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_OneComponent8,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                [kCVPixelBufferPoolMinimumBufferCountKey as String: 3] as CFDictionary,
                                attributes as CFDictionary, &pool)
        self.pool = pool
    }

    /// Буфер из пула с байтами маски.
    public func make(bytes: [UInt8]) -> CVPixelBuffer? {
        guard let pool else {
            return nil
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer.flatMap { MaskBuffers.write(bytes, to: $0) }
    }
}
