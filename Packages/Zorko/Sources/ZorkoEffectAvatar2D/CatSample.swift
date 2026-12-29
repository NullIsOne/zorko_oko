import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZorkoEffects

/// Встроенный персонаж «Кот»: нарисован кодом, чужих картинок нет. Точки — от левого верхнего угла картинки.
enum CatSample {
    /// Части кота; имя файла — `<имя>.png`.
    enum Part: String, CaseIterable {
        case ears, head, white, pupil, lidHalf, lidClosed, brow, muzzle, mouth1, mouth2, mouth3

        var file: String { "\(rawValue).png" }

        /// Рот — на сколько точек раскрыт, веко — какую долю глаза закрывает.
        var amount: Double {
            switch self {
            case .lidHalf: 0.5
            case .lidClosed: 0.72
            case .mouth1: 40
            case .mouth2: 90
            case .mouth3: 150
            default: 0
            }
        }

        var size: CGSize {
            switch self {
            case .ears: CGSize(width: 860, height: 380)
            case .head: CGSize(width: 900, height: 800)
            case .white, .lidHalf, .lidClosed: CGSize(width: 200, height: 210)
            case .pupil: CGSize(width: 104, height: 120)
            case .brow: CGSize(width: 170, height: 60)
            case .muzzle: CGSize(width: 860, height: 300)
            case .mouth1, .mouth2, .mouth3: CGSize(width: 240, height: 190)
            }
        }
    }

    static let description = AvatarDescription(canvas: [1000, 1100], face: [280, 440, 440, 440], layers: [
        layer(.ears, 500, 240, depth: -60),
        layer(.head, 500, 640),
        layer(.white, 330, 560, depth: 60),
        layer(.white, 670, 560, depth: 60),
        layer(.pupil, 330, 565, depth: 66, gaze: [34, 30]),
        layer(.pupil, 670, 565, depth: 66, gaze: [34, 30]),
        lid(330, .leftEye),
        lid(670, .rightEye),
        layer(.brow, 330, 415, depth: 60, brow: 34),
        layer(.brow, 670, 415, depth: 60, brow: 34),
        AvatarDescription.Layer(frames: [nil, Part.mouth1.file, Part.mouth2.file, Part.mouth3.file], driver: .mouth,
                                at: [500, 860], depth: 95),
        layer(.muzzle, 500, 750, depth: 100),
    ])

    /// Zip, как его собрал бы пользователь; пусто — картинки не нарисовались, импорт об этом скажет.
    static func archive() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let json = try? encoder.encode(description) else {
            return Data()
        }
        let entries = [ZipArchive.Entry(path: AvatarDescription.fileName, data: json)]
            + Part.allCases.map { ZipArchive.Entry(path: $0.file, data: png($0)) }
        return (try? ZipArchive.write(entries)) ?? Data()
    }

    static func png(_ part: Part) -> Data {
        let size = part.size, data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return Data()
        }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        draw(part, in: context, size: size)
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }
}

// MARK: - Private

private extension CatSample {
    static let fur = color(0.96, 0.66, 0.36)
    static let stripe = color(0.83, 0.47, 0.22)
    static let line = color(0.33, 0.19, 0.13)
    static let cream = color(1, 0.94, 0.85)
    static let pink = color(0.95, 0.55, 0.55)

    static func color(_ red: Double, _ green: Double, _ blue: Double) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    static func layer(_ part: Part, _ x: Double, _ y: Double, depth: Double = 0, gaze: [Double]? = nil,
                      brow: Double? = nil) -> AvatarDescription.Layer {
        AvatarDescription.Layer(image: part.file, at: [x, y], gaze: gaze, brow: brow, depth: depth)
    }

    /// Веко поверх глаза: зрачок под ним не торчит.
    static func lid(_ x: Double, _ driver: AvatarDescription.Driver) -> AvatarDescription.Layer {
        AvatarDescription.Layer(frames: [Part.lidClosed.file, Part.lidHalf.file, nil], driver: driver, at: [x, 560], depth: 67)
    }

    static func draw(_ part: Part, in context: CGContext, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        switch part {
        case .ears: drawEars(in: context, width: size.width)
        case .head: drawHead(in: context, bounds: bounds)
        case .white: oval(bounds.insetBy(dx: 10, dy: 10), fill: color(1, 1, 1), in: context)
        case .pupil:
            context.setFillColor(color(0.13, 0.1, 0.1))
            context.fillEllipse(in: bounds)
            context.setFillColor(color(1, 1, 1))
            context.fillEllipse(in: CGRect(x: 56, y: 18, width: 30, height: 34))
        case .lidHalf, .lidClosed: drawLid(to: part.amount, in: context, bounds: bounds)
        case .brow:
            context.addPath(curve(from: CGPoint(x: 14, y: 46), control: CGPoint(x: 85, y: 2), to: CGPoint(x: 156, y: 46)))
            stroke(line, 18, in: context)
        case .muzzle: drawMuzzle(in: context)
        case .mouth1, .mouth2, .mouth3: drawMouth(open: part.amount, in: context)
        }
    }

    static func drawEars(in context: CGContext, width: CGFloat) {
        for side in [-1.0, 1] {
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: width / 2 + side * x, y: y)
            }
            triangle([point(410, 30), point(60, 300), point(400, 370)], fill: fur, outline: true, in: context)
            triangle([point(365, 100), point(160, 290), point(355, 340)], fill: pink, outline: false, in: context)
        }
    }

    static func drawHead(in context: CGContext, bounds: CGRect) {
        let head = CGPath(roundedRect: bounds.insetBy(dx: 12, dy: 12), cornerWidth: 400, cornerHeight: 370, transform: nil)
        context.addPath(head)
        context.setFillColor(fur)
        context.fillPath()
        // Полоски не выходят за голову.
        context.saveGState()
        context.addPath(head)
        context.clip()
        for (x, bottom) in [(370.0, 130.0), (450, 170), (530, 130)] {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: bottom))
        }
        for side in [-1.0, 1] {
            for y in [420.0, 510] {
                context.move(to: CGPoint(x: 450 + side * 450, y: y))
                context.addLine(to: CGPoint(x: 450 + side * 350, y: y + 14))
            }
        }
        stroke(stripe, 34, in: context)
        context.restoreGState()
        context.addPath(head)
        stroke(line, 16, in: context)
    }

    /// Веко цвета шерсти закрывает глаз вместе с обводкой сверху на долю `part`, по краю — линия ресниц.
    static func drawLid(to part: Double, in context: CGContext, bounds: CGRect) {
        let eye = bounds, edge = bounds.height * part
        context.saveGState()
        context.addEllipse(in: eye)
        context.clip()
        context.setFillColor(fur)
        // Закрытый глаз закрыт целиком, полузакрытый — до линии.
        context.fill(part > 0.6 ? bounds : CGRect(x: 0, y: 0, width: bounds.width, height: edge + 14))
        context.restoreGState()
        let half = sqrt(max(1 - pow((edge - bounds.midY) / (eye.height / 2), 2), 0)) * eye.width / 2
        context.addPath(curve(from: CGPoint(x: bounds.midX - half + 6, y: edge), control: CGPoint(x: bounds.midX, y: edge + 34),
                              to: CGPoint(x: bounds.midX + half - 6, y: edge)))
        stroke(line, 14, in: context)
    }

    /// Щёки, нос и усы: ближе всего к зрителю. Рот — под щеками.
    static func drawMuzzle(in context: CGContext) {
        context.setFillColor(cream)
        for side in [-1.0, 1] {
            context.fillEllipse(in: CGRect(x: 430 + side * 72 - 92, y: 62, width: 184, height: 142))
        }
        // Отдельным проходом: fillEllipse сбрасывает накопленный контур.
        for side in [-1.0, 1] {
            for (y, end) in [(110.0, 70.0), (135, 135), (160, 200)] {
                context.move(to: CGPoint(x: 430 + side * 190, y: y))
                context.addLine(to: CGPoint(x: 430 + side * 415, y: end))
            }
        }
        stroke(line, 7, in: context)
        context.addPath(curve(from: CGPoint(x: 430, y: 170), control: CGPoint(x: 370, y: 215), to: CGPoint(x: 325, y: 172)))
        context.addPath(curve(from: CGPoint(x: 430, y: 170), control: CGPoint(x: 490, y: 215), to: CGPoint(x: 535, y: 172)))
        context.move(to: CGPoint(x: 430, y: 100))
        context.addLine(to: CGPoint(x: 430, y: 170))
        stroke(line, 11, in: context)
        triangle([CGPoint(x: 378, y: 50), CGPoint(x: 482, y: 50), CGPoint(x: 430, y: 108)], fill: pink, outline: true, in: context)
    }

    /// Рот раскрывается вниз из-под щёк на `open` точек.
    static func drawMouth(open: Double, in context: CGContext) {
        let width = 110 + open * 0.4
        let mouth = CGRect(x: 120 - width / 2, y: 20 - open * 0.1, width: width, height: open + 20)
        oval(mouth, fill: color(0.45, 0.13, 0.15), in: context)
        guard open > 60 else {
            return
        }
        context.saveGState()
        context.addEllipse(in: mouth.insetBy(dx: 7, dy: 7))
        context.clip()
        context.setFillColor(pink)
        context.fillEllipse(in: CGRect(x: 120 - width * 0.32, y: mouth.maxY - open * 0.45, width: width * 0.64, height: open * 0.6))
        context.restoreGState()
    }

    static func oval(_ rect: CGRect, fill: CGColor, in context: CGContext) {
        context.setFillColor(fill)
        context.fillEllipse(in: rect)
        context.addEllipse(in: rect)
        stroke(line, 12, in: context)
    }

    static func triangle(_ corners: [CGPoint], fill: CGColor, outline: Bool, in context: CGContext) {
        let path = CGMutablePath()
        path.addLines(between: corners)
        path.closeSubpath()
        context.addPath(path)
        context.setFillColor(fill)
        context.fillPath()
        context.addPath(path)
        stroke(outline ? line : fill, outline ? 16 : 24, in: context)
    }

    static func curve(from start: CGPoint, control: CGPoint, to end: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path
    }

    static func stroke(_ color: CGColor, _ width: CGFloat, in context: CGContext) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.strokePath()
    }
}
