import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Встроенные примеры картинок: рисуются кодом, чужих файлов в репозитории нет.
enum PictureSample: String, CaseIterable {
    case frame
    case circle
    case checks

    var title: String {
        switch self {
        case .frame: "Рамка"
        case .circle: "Круглое окно"
        case .checks: "Клетка"
        }
    }

    var size: CGSize {
        switch self {
        case .frame: CGSize(width: 1920, height: 1080)
        case .circle: CGSize(width: 1080, height: 1080)
        case .checks: CGSize(width: 256, height: 256)
        }
    }

    /// Пусто — картинка не нарисовалась; импорт тогда скажет, что это не картинка.
    func png() -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return Data()
        }
        draw(in: context, bounds: CGRect(origin: .zero, size: size))
        return context.makeImage().map(Self.png) ?? Data()
    }

    static func png(_ image: CGImage) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }
}

// MARK: - Private

private extension PictureSample {
    func draw(in context: CGContext, bounds: CGRect) {
        switch self {
        case .frame:
            // Кремовое паспарту со скруглённым окном и тонкой линией внутри.
            let window = bounds.insetBy(dx: 60, dy: 60)
            context.setFillColor(red: 0.96, green: 0.93, blue: 0.87, alpha: 1)
            context.addRect(bounds)
            context.addPath(Self.rounded(window, radius: 48))
            context.fillPath(using: .evenOdd)
            context.setStrokeColor(red: 0.76, green: 0.58, blue: 0.33, alpha: 1)
            context.setLineWidth(6)
            context.addPath(Self.rounded(window.insetBy(dx: -16, dy: -16), radius: 60))
            context.strokePath()
        case .circle:
            context.setFillColor(gray: 1, alpha: 1)
            context.fillEllipse(in: bounds.insetBy(dx: 40, dy: 40))
        case .checks:
            context.setFillColor(red: 0.23, green: 0.33, blue: 0.38, alpha: 1)
            context.fill(bounds)
            context.setFillColor(red: 0.29, green: 0.41, blue: 0.46, alpha: 1)
            let half = bounds.width / 2
            context.fill(CGRect(x: 0, y: 0, width: half, height: half))
            context.fill(CGRect(x: half, y: half, width: half, height: half))
        }
    }

    static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}
