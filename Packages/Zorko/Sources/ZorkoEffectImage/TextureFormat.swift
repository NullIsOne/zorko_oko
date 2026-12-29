import CoreImage
import ZorkoEffects

/// Фон-текстура: картинка вместо фона (или другой области) — на весь кадр или плиткой.
public struct TextureFormat: PictureFormat {
    /// Номера — значения в `effect.json`: порядок не менять.
    enum Mode: Int, CaseIterable, Sendable {
        case fill
        case stretch
        case tile

        var title: String {
            switch self {
            case .fill: "Заполнить"
            case .stretch: "Растянуть"
            case .tile: "Замостить"
            }
        }
    }

    static let mode = EffectParameter(id: "mode", title: "Как положить", options: Mode.allCases.map(\.title))
    /// Высота плитки в долях высоты кадра.
    static let tile = EffectParameter(id: "tile", title: "Размер плитки", range: 0.05 ... 1, defaultValue: 0.25)

    public let id = "image.texture"
    public let title = "Фон-текстура"
    public var parameters: [EffectParameter] { [Self.mode, Self.tile] }
    public var samples: [EffectSample] { [sample(.checks)] }
    public var defaultArea: CustomEffect.Area { .background }

    public init() {}

    func content(_ picture: Picture) -> any EffectContent {
        TextureContent(picture: picture)
    }
}

struct TextureContent: PictureContent {
    /// Меньше — это плитка, а не фон целиком.
    static let tileSide: CGFloat = 640

    let picture: Picture

    var suggestedParameters: [String: Double] {
        max(picture.size.width, picture.size.height) < Self.tileSide
            ? [TextureFormat.mode.id: Double(TextureFormat.Mode.tile.rawValue)] : [:]
    }

    func stage(parameters: [String: Double]) -> any EffectStage {
        TextureStage(picture: picture, mode: .init(rawValue: Int(TextureFormat.mode.value(in: parameters))) ?? .fill,
                     tile: TextureFormat.tile.value(in: parameters))
    }
}

struct TextureStage: EffectStage {
    let picture: Picture
    let mode: TextureFormat.Mode
    let tile: Double

    func apply(to frame: EffectFrame) -> CIImage {
        let texture: CIImage
        switch mode {
        case .fill:
            texture = picture.image(in: Placement(fit: .fill).rect(for: picture.size, in: frame.visible))
        case .stretch:
            texture = picture.image(in: Placement(fit: .stretch).rect(for: picture.size, in: frame.visible))
        case .tile:
            // Первая плитка — в левом верхнем углу видимой части; размер — в целых пикселях, чтобы не было швов.
            let height = max((frame.visible.height * tile).rounded(), 1), width = max((height * picture.aspect).rounded(), 1)
            let rect = CGRect(x: frame.visible.minX, y: frame.visible.maxY - height, width: width, height: height)
            texture = picture.tiled(from: rect)
        }
        return texture.cropped(to: frame.image.extent).composited(over: frame.image)
    }
}
