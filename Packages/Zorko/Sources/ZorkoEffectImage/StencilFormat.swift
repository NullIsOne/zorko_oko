import CoreImage.CIFilterBuiltins
import ZorkoEffects

/// Трафарет: кадр виден только сквозь рисунок. Рисунок — непрозрачное, а у картинки без прозрачности — светлое.
public struct StencilFormat: PictureFormat {
    /// Номера — значения в `effect.json`: порядок не менять.
    enum Outside: Int, CaseIterable, Sendable {
        case black
        case white
        case blur

        var title: String {
            switch self {
            case .black: "Чёрное"
            case .white: "Белое"
            case .blur: "Размытый кадр"
            }
        }
    }

    static let outside = EffectParameter(id: "outside", title: "Вокруг", options: Outside.allCases.map(\.title))
    static let inverted = EffectParameter(id: "inverted", title: "Кадр виден", options: ["Внутри рисунка", "Снаружи рисунка"])

    public let id = "image.stencil"
    public let title = "Трафарет"
    public var parameters: [EffectParameter] { Placement.parameters + [Self.outside, Self.inverted] }
    public var samples: [EffectSample] { [sample(.circle)] }

    public init() {}

    func content(_ picture: Picture) -> any EffectContent {
        StencilContent(picture: picture)
    }
}

struct StencilContent: PictureContent {
    let picture: Picture

    func stage(parameters: [String: Double]) -> any EffectStage {
        StencilStage(picture: picture, placement: Placement(parameters),
                     outside: .init(rawValue: Int(StencilFormat.outside.value(in: parameters))) ?? .black,
                     isInverted: StencilFormat.inverted.value(in: parameters) > 0)
    }
}

struct StencilStage: EffectStage {
    /// Размытие вокруг — доля высоты кадра.
    static let blur = 0.03

    let picture: Picture
    let placement: Placement
    let outside: StencilFormat.Outside
    let isInverted: Bool

    func apply(to frame: EffectFrame) -> CIImage {
        let extent = frame.image.extent
        let around: CIImage = switch outside {
        case .black: CIImage(color: .black).cropped(to: extent)
        case .white: CIImage(color: .white).cropped(to: extent)
        case .blur:
            frame.image.clampedToExtent().applyingGaussianBlur(sigma: frame.visible.height * Self.blur).cropped(to: extent)
        }
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = isInverted ? around : frame.image
        blend.backgroundImage = isInverted ? frame.image : around
        blend.maskImage = mask(frame).cropped(to: extent)
        return blend.outputImage ?? frame.image
    }
}

// MARK: - Private

private extension StencilStage {
    /// Красный канал: 1 — рисунок.
    func mask(_ frame: EffectFrame) -> CIImage {
        // Прозрачность или яркость — в красный канал.
        let weights = picture.hasTransparency
            ? CIVector(x: 0, y: 0, z: 0, w: 1)
            : CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let none = CIVector(x: 0, y: 0, z: 0, w: 0)
        return picture.image(in: placement.rect(for: picture.size, in: frame.visible))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": weights, "inputGVector": none, "inputBVector": none, "inputAVector": none,
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
            .composited(over: CIImage(color: .black))
    }
}
