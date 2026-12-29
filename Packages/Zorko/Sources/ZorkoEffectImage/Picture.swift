import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZorkoEffects

/// Картинка эффекта: повёрнута по метке камеры, приведена к sRGB и при нужде уменьшена.
package struct Picture: Sendable {
    static let fileTypes = ["png", "heic", "heif", "jpg", "jpeg"]
    static let maximumSide = 4096
    /// Предел исходника: картинка больше заняла бы при чтении сотни мегабайт, сколько бы ни весил файл.
    static let maximumPixels = 100_000_000
    /// Сторона, до которой делаются уменьшенные копии.
    private static let smallestSide = 256
    private static let contentTypes = [UTType.png, .jpeg, .heic, .heif].map(\.identifier)

    package let size: CGSize
    /// Размер исходника, если картинку пришлось уменьшить.
    let reducedFrom: CGSize?
    let hasTransparency: Bool
    /// Сквозь середину виден кадр: это рамка.
    let isHollow: Bool
    /// От целой картинки вдвое меньше на каждом шаге: мелкий логотип берётся из мелкой копии — без ряби и без чтения
    /// 4096 точек на каждый кадр.
    private let levels: [CIImage]

    package init(_ data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, Self.contentTypes.contains(type) else {
            throw EffectError.invalidContent("Это не картинка: подходят PNG, JPEG и HEIC")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        guard let width = properties?[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties?[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
            throw Self.damaged
        }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= Self.maximumPixels else {
            throw EffectError.invalidContent(
                "Слишком большая картинка: \(width)×\(height), можно до \(Self.maximumPixels / 1_000_000) мегапикселей"
            )
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), Self.maximumSide)]
        // Недокачанный файл ImageIO открывает без ошибки: недостающее видно в превью до «Добавить».
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              var bitmap = Bitmap(decoded, width: decoded.width, height: decoded.height) else {
            throw Self.damaged
        }
        size = CGSize(width: bitmap.width, height: bitmap.height)
        // Повёрнутая камерой картинка меняет стороны местами — исходный размер показываем так же.
        let isTurned = (width > height) != (bitmap.width > bitmap.height) && width != height
        reducedFrom = max(width, height) > Self.maximumSide
            ? CGSize(width: isTurned ? height : width, height: isTurned ? width : height) : nil
        var levels = [bitmap.image]
        while max(bitmap.width, bitmap.height) > Self.smallestSide,
              let half = Bitmap(bitmap.cgImage, width: max(bitmap.width / 2, 1), height: max(bitmap.height / 2, 1)) {
            bitmap = half
            levels.append(half.image)
        }
        self.levels = levels
        hasTransparency = bitmap.hasTransparency
        isHollow = bitmap.centerAlpha < 128
    }

    var aspect: CGFloat { size.width / size.height }

    /// Картинка точно в прямоугольнике, края ровные. Прямоугольник — в целых пикселях.
    func image(in rect: CGRect) -> CIImage {
        let level = level(atLeast: rect.size)
        return level.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY)
                .scaledBy(x: rect.width / level.extent.width, y: rect.height / level.extent.height))
            .cropped(to: rect)
    }

    /// Картинка размером `size` с левым нижним углом в нуле, затем `transform`; `scale` — во сколько раз он её
    /// меняет. Края прозрачные: для частей персонажа, которые поворачиваются.
    package func image(size: CGSize, transform: CGAffineTransform, scale: CGFloat) -> CIImage {
        let level = level(atLeast: CGSize(width: size.width * scale, height: size.height * scale))
        return level.transformed(by: CGAffineTransform(scaleX: size.width / level.extent.width, y: size.height / level.extent.height)
            .concatenating(transform))
    }

    /// Плитка по всей плоскости: одна из них занимает `rect`.
    func tiled(from rect: CGRect) -> CIImage {
        // Плитка сначала рисуется в целых пикселях: иначе между соседними видны швы.
        image(in: rect).applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: NSAffineTransform()])
    }
}

// MARK: - Private

private extension Picture {
    static var damaged: EffectError { .invalidContent("Картинка повреждена") }

    /// Самая мелкая копия, которую не придётся увеличивать.
    func level(atLeast size: CGSize) -> CIImage {
        levels.last { $0.extent.width >= size.width && $0.extent.height >= size.height } ?? levels[0]
    }
}

/// Пиксели sRGB с умноженной прозрачностью. Конвейер кадра работает без управления цветом, поэтому картинка
/// переводится в sRGB один раз здесь, а не на каждый кадр.
private struct Bitmap {
    let cgImage: CGImage
    private let context: CGContext

    init?(_ source: CGImage, width: Int, height: Int) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            return nil
        }
        cgImage = image
        self.context = context
    }

    var width: Int { cgImage.width }
    var height: Int { cgImage.height }

    /// Значения как есть, без цветового профиля.
    var image: CIImage { CIImage(cgImage: cgImage, options: [.colorSpace: NSNull()]) }

    var centerAlpha: UInt8 { alpha(width / 2, height / 2) }

    /// Хоть что-то заметно прозрачное; вызывается у самой мелкой копии.
    var hasTransparency: Bool {
        (0 ..< height).contains { y in (0 ..< width).contains { alpha($0, y) < 250 } }
    }

    private func alpha(_ x: Int, _ y: Int) -> UInt8 {
        context.data?.load(fromByteOffset: y * context.bytesPerRow + x * 4 + 3, as: UInt8.self) ?? 255
    }
}
