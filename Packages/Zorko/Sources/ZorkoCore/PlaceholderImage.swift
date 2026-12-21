import CoreGraphics
import CoreText
import CoreVideo
import Foundation

/// Кадр-заглушка с заголовком и подсказкой: тёмный фон, текст по центру.
public enum PlaceholderImage {
    /// Фон карточки (и полей у вписанных картинок): тёмный нейтральный, байты BGRA.
    public static let background: (blue: UInt8, green: UInt8, red: UInt8) = (38, 31, 28)

    public static func make(title: String, subtitle: String, format: OutputFormat) -> CVPixelBuffer? {
        guard let buffer = PixelBufferPool(width: format.width, height: format.height).make() else {
            return nil
        }
        let width = format.width, height = format.height
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        else { return nil }

        context.setFillColor(CGColor(red: CGFloat(background.red) / 255, green: CGFloat(background.green) / 255,
                                      blue: CGFloat(background.blue) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = CGFloat(height) / 720
        drawCentered(title, style: TextStyle(size: 44 * scale, alpha: 0.95),
                     y: CGFloat(height) / 2 + 10 * scale, in: context, width: width)
        drawCentered(subtitle, style: TextStyle(size: 24 * scale, alpha: 0.6),
                     y: CGFloat(height) / 2 - 40 * scale, in: context, width: width)
        return buffer
    }
}

// MARK: - Private

private extension PlaceholderImage {
    struct TextStyle {
        let size: CGFloat
        let alpha: CGFloat
    }

    static func drawCentered(_ text: String, style: TextStyle, y: CGFloat, in context: CGContext, width: Int) {
        let font = CTFontCreateUIFontForLanguage(.system, style.size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, style.size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: style.alpha),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX, y: y)
        CTLineDraw(line, context)
    }
}
