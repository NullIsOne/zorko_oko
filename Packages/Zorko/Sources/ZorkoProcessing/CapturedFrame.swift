import CoreVideo
import Foundation
import ZorkoCore

/// Снимок живого кадра до эффектов: пиксели, маска, глубина и настройки, с которыми он обрабатывался.
/// Пиксели — своя копия: буфер источника возвращается в его пул.
public struct CapturedFrame: @unchecked Sendable {
    public let frame: VideoFrame
    public let configuration: EffectsConfiguration

    public init(frame: VideoFrame, configuration: EffectsConfiguration) {
        self.frame = frame
        self.configuration = configuration
    }

    /// nil — не хватило памяти на копию.
    init?(copying frame: VideoFrame, configuration: EffectsConfiguration) {
        guard let copy = Self.copy(frame.pixelBuffer) else {
            return nil
        }
        var captured = VideoFrame(pixelBuffer: copy, time: frame.time, depth: frame.depth, personMask: frame.personMask,
                                  face: frame.face)
        captured.avatarRig = frame.avatarRig
        // На снимке аватар уже появился целиком.
        captured.avatarRig?.opacity = 1
        self.init(frame: captured, configuration: configuration)
    }

    /// Рисованный кадр, когда живого нет: серая шкала и цветные полосы, в середине «человек» телесного цвета с маской.
    public static func testCard() -> CapturedFrame? {
        let width = 640, height = 360
        let person = CGRect(x: 230, y: 70, width: 180, height: 290)
        guard let buffer = PixelBufferPool(width: width, height: height).make(),
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        // Начало координат — внизу: шкала сверху, полосы под ней, «человек» стоит на нижнем крае.
        let bars: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.2, 0.2), (0.85, 0.6, 0.2), (0.3, 0.6, 0.3), (0.2, 0.55, 0.65),
                                                   (0.25, 0.35, 0.7), (0.55, 0.3, 0.6)]
        let barWidth = CGFloat(width) / CGFloat(bars.count)
        for (index, color) in bars.enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: CGFloat(index) * barWidth, y: 0, width: barWidth, height: 300))
        }
        for step in 0 ..< 16 {
            context.setFillColor(gray: CGFloat(step) / 15, alpha: 1)
            context.fill(CGRect(x: step * width / 16, y: 300, width: width / 16, height: 60))
        }
        let body = person.offsetBy(dx: 0, dy: -person.minY)
        context.setFillColor(red: 0.85, green: 0.66, blue: 0.55, alpha: 1)
        context.fill(body)
        var mask = Mask8(width: width, height: height)
        for y in Int(person.minY) ..< Int(person.maxY) {
            for x in Int(person.minX) ..< Int(person.maxX) {
                mask.bytes[y * width + x] = 255
            }
        }
        return CapturedFrame(frame: VideoFrame(pixelBuffer: buffer, personMask: mask.pixelBuffer()),
                             configuration: EffectsConfiguration())
    }
}

// MARK: - Private

private extension CapturedFrame {
    static func copy(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let height = CVPixelBufferGetHeight(source)
        guard let copy = PixelBufferPool(width: CVPixelBufferGetWidth(source), height: height).make() else {
            return nil
        }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(source), let to = CVPixelBufferGetBaseAddress(copy) else {
            return nil
        }
        let fromRow = CVPixelBufferGetBytesPerRow(source), toRow = CVPixelBufferGetBytesPerRow(copy)
        for y in 0 ..< height {
            memcpy(to + y * toRow, from + y * fromRow, min(fromRow, toRow))
        }
        return copy
    }
}
