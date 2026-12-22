import CoreGraphics
import Foundation
import ImageIO

/// Картинка для того, что держится в кадре (свой предмет на ладони): совпадают по `id`.
public struct StickerImage: @unchecked Sendable, Equatable {
    public let id: String
    public let image: CGImage

    public init(id: String, image: CGImage) {
        self.id = id
        self.image = image
    }

    public static func == (lhs: StickerImage, rhs: StickerImage) -> Bool {
        lhs.id == rhs.id
    }
}

/// Что держится в кадре, пока держат жест: 🍔 между ладонями, предмет на ладони.
public enum Sticker: Sendable, Equatable {
    case emoji(String)
    case image(StickerImage)
}

public extension StickerImage {
    /// Свои картинки — PNG, JPEG, HEIC (прозрачность сохраняется).
    static let fileExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    /// Большая сторона картинки после загрузки, пиксели: в кадре предмет не больше трети кадра 1080p.
    static let maximumSide = 512

    /// Картинка из файла, уменьшенная до `maximumSide`; nil — не картинка или не читается.
    static func load(_ url: URL) -> StickerImage? {
        guard fileExtensions.contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return StickerImage(id: url.path, image: image)
    }
}
