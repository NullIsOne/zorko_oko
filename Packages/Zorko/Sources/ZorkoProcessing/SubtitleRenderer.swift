import CoreGraphics
import CoreText
import CoreVideo
import Foundation

/// Где субтитры в кадре.
public enum SubtitlePosition: String, Codable, CaseIterable, Sendable {
    case bottom
    case top
}

/// Вид субтитров.
public struct SubtitleStyle: Codable, Equatable, Hashable, Sendable {
    /// Размер букв — доля высоты кадра выхода.
    public static let sizeRange: ClosedRange<Double> = 0.03 ... 0.1

    public var font = OverlayFont.system
    public var size = 0.055
    public var textColor = OverlayColor.white
    /// Плашка под строкой; прозрачность — в `alpha`.
    public var plateColor = OverlayColor(red: 0, green: 0, blue: 0, alpha: 0.55)
    public var position = SubtitlePosition.bottom

    public init() {}

    enum CodingKeys: String, CodingKey {
        case font, size, textColor, plateColor, position
    }

    /// Новые поля и незнакомое положение читаются с умолчаниями.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SubtitleStyle()
        font = try container.decodeIfPresent(OverlayFont.self, forKey: .font) ?? defaults.font
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? defaults.size
        textColor = try container.decodeIfPresent(OverlayColor.self, forKey: .textColor) ?? defaults.textColor
        plateColor = try container.decodeIfPresent(OverlayColor.self, forKey: .plateColor) ?? defaults.plateColor
        let position = try container.decodeIfPresent(String.self, forKey: .position)
        self.position = position.flatMap(SubtitlePosition.init(rawValue:)) ?? defaults.position
    }

    /// Размер в допустимых пределах.
    public var clampedSize: Double {
        min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
    }
}

/// Субтитры поверх итогового кадра: после эффектов, приватности и реакций, до затемнения и «Скоро вернусь»
/// (поверх заглушек не рисуются). Текст раскладывает `SubtitleLayout`, строки рисуются Core Text с плашкой
/// и тенью в кешируемые картинки и перерисовываются, только когда меняется текст строки или вид; в кадр
/// картинка кладётся Core Graphics (как реакции: без лишнего прохода GPU). Пока надписи нет, кадр не трогается.
///
/// Надпись не отражается: ни в кадре собеседника, ни в зеркальном превью (там она рисуется поверх отражённой
/// копии кадра), иначе её не прочитать.
public final class SubtitleRenderer: @unchecked Sendable {
    /// Отступ строк от края кадра — доля высоты.
    public static let margin = 0.06

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    // Под `lock`.
    private var layout = SubtitleLayout()
    private var lockedStyle = SubtitleStyle()
    /// Ширина строк, пт, для шрифта `measuredFor`: раскладка меряет строки каждый кадр.
    private var widths: [String: Double] = [:]
    private var measuredFor: FontKey?
    private var measuringFont: CTFont?
    // Только на потоке обработки.
    private var cache: [LineKey: CGImage] = [:]

    public convenience init() {
        self.init { ProcessInfo.processInfo.systemUptime }
    }

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    init(clock: @escaping @Sendable () -> TimeInterval) {
        self.clock = clock
    }

    public var style: SubtitleStyle {
        get { lock.withLock { lockedStyle } }
        set { lock.withLock { lockedStyle = newValue } }
    }

    /// Пришло распознавание (`SubtitleLayout.apply`). С любого потока.
    public func apply(text: String, isFinal: Bool) {
        let now = clock()
        lock.withLock { layout.apply(text: text, isFinal: isFinal, now: now) }
    }

    /// Стереть надпись (субтитры выключили). С любого потока.
    public func clear() {
        lock.withLock { layout.clear() }
    }

    /// Надпись сейчас видна в кадре шириной `width` и высотой `height`.
    public func isVisible(width: Int, height: Int) -> Bool {
        current(width: Double(width), height: Double(height)).frame.isVisible
    }

    /// Рисует субтитры прямо в `buffer` (BGRA) и возвращает его же. Только на потоке обработки.
    @discardableResult
    public func render(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let (frame, style) = current(width: Double(width), height: Double(height))
        guard frame.isVisible else {
            return buffer
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return buffer
        }
        draw(frame, style: style, width: Double(width), height: Double(height), in: context)
        return buffer
    }

    /// Субтитры в зеркальное превью: `context` — уже отражённая уменьшенная копия кадра выхода размера
    /// `outputSize`. Надпись рисуется как в кадре выхода, не отражённой. Только на потоке обработки.
    public func renderPreview(in context: CGContext, outputSize: CGSize) {
        guard outputSize.width > 0, outputSize.height > 0 else {
            return
        }
        let (frame, style) = current(width: outputSize.width, height: outputSize.height)
        guard frame.isVisible else {
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: Double(context.width) / outputSize.width, y: Double(context.height) / outputSize.height)
        draw(frame, style: style, width: outputSize.width, height: outputSize.height, in: context)
    }
}

// MARK: - Private

private extension SubtitleRenderer {
    struct FontKey: Hashable {
        let font: OverlayFont
        let size: Double
    }

    struct LineKey: Hashable {
        let text: String
        let style: SubtitleStyle
        let height: Int
    }

    /// Раскладка на сейчас под кадр этого размера.
    func current(width: Double, height: Double) -> (frame: SubtitleFrame, style: SubtitleStyle) {
        let now = clock()
        return lock.withLock {
            let style = lockedStyle
            let font = measuringFontLocked(FontKey(font: style.font, size: style.clampedSize * height))
            let padding = Self.padding(style, height: height) * 2
            let frame = layout.frame(now: now) { text in
                let measured = widths[text] ?? OverlayText.width(text, font: font)
                widths[text] = measured
                return (measured + padding) / max(width, 1)
            }
            if widths.count > 512 {
                widths = [:]
            }
            return (frame, style)
        }
    }

    /// Под `lock`: шрифт для измерения; сменился шрифт или размер — ширины меряются заново.
    func measuringFontLocked(_ key: FontKey) -> CTFont {
        if key != measuredFor || measuringFont == nil {
            measuredFor = key
            measuringFont = key.font.ctFont(size: key.size)
            widths = [:]
        }
        return measuringFont ?? key.font.ctFont(size: key.size)
    }

    /// Поля плашки по бокам, пт.
    static func padding(_ style: SubtitleStyle, height: Double) -> Double {
        style.clampedSize * height * 0.4
    }

    func draw(_ frame: SubtitleFrame, style: SubtitleStyle, width: Double, height: Double, in context: CGContext) {
        let images = frame.lines.compactMap { line(text: $0, style: style, height: height) }
        let gap = style.clampedSize * height * 0.15
        let total = images.map { Double($0.height) }.reduce(0, +) + gap * Double(max(images.count - 1, 0))
        let margin = Self.margin * height
        // y снизу, как у Core Graphics: верх блока строк.
        var top = style.position == .bottom ? margin + total : height - margin
        context.saveGState()
        context.setAlpha(frame.opacity)
        for image in images {
            let size = CGSize(width: image.width, height: image.height)
            let rect = CGRect(x: ((width - size.width) / 2).rounded(), y: (top - size.height).rounded(),
                              width: size.width, height: size.height)
            context.draw(image, in: rect)
            top -= size.height + gap
        }
        context.restoreGState()
        if cache.count > 32 {
            let keep = Set(frame.lines.map { LineKey(text: $0, style: style, height: Int(height)) })
            cache = cache.filter { keep.contains($0.key) }
        }
    }

    /// Картинка строки: плашка, тень и текст. Из кеша, пока текст и вид те же.
    func line(text: String, style: SubtitleStyle, height: Double) -> CGImage? {
        let key = LineKey(text: text, style: style, height: Int(height))
        if let cached = cache[key] {
            return cached
        }
        let image = Self.lineImage(text, style: style, height: height)
        cache[key] = image
        return image
    }

    static func lineImage(_ text: String, style: SubtitleStyle, height: Double) -> CGImage? {
        let size = style.clampedSize * height
        let font = style.font.ctFont(size: size)
        let line = OverlayText.line(text, font: font, color: style.textColor)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let padding = padding(style, height: height)
        let vertical = size * 0.2
        let width = Int((textWidth + padding * 2).rounded(.up))
        let imageHeight = Int((ascent + descent + vertical * 2).rounded(.up))
        guard width > 0, imageHeight > 0,
              let context = CGContext(data: nil, width: width, height: imageHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return nil
        }
        let plate = CGRect(x: 0, y: 0, width: width, height: imageHeight)
        context.setFillColor(style.plateColor.cgColor)
        context.addPath(CGPath(roundedRect: plate, cornerWidth: size * 0.3, cornerHeight: size * 0.3, transform: nil))
        context.fillPath()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.05), blur: size * 0.12,
                          color: OverlayColor.black.withAlpha(0.8).cgColor)
        context.textPosition = CGPoint(x: padding, y: vertical + descent)
        CTLineDraw(line, context)
        return context.makeImage()
    }
}
