import CoreImage
import ZorkoEffects

/// Картинка поверх кадра: рамка, логотип, «скоро вернусь».
public struct OverlayFormat: PictureFormat {
    static let opacity = EffectParameter(id: "opacity", title: "Непрозрачность", range: 0 ... 1, defaultValue: 1)

    public let id = "image.overlay"
    public let title = "Наложение"
    public var parameters: [EffectParameter] { Placement.parameters + [Self.opacity] }
    public var samples: [EffectSample] { [sample(.frame)] }

    public init() {}

    func content(_ picture: Picture) -> any EffectContent {
        OverlayContent(picture: picture)
    }
}

struct OverlayContent: PictureContent {
    /// Логотип — в правом нижнем углу с отступом.
    static let logo = [Placement.scale.id: 0.25, Placement.x.id: 0.96, Placement.y.id: 0.06]

    let picture: Picture

    /// Картинка размером с кадр ложится на весь кадр (рамка растягивается, чтобы не потерять края), остальное — логотип.
    var suggestedParameters: [String: Double] {
        guard (1.2 ... 2.4).contains(picture.aspect), picture.size.width >= 640 else {
            return Self.logo
        }
        return [Placement.fit.id: Double((picture.isHollow ? Placement.Fit.stretch : .fill).rawValue)]
    }

    func stage(parameters: [String: Double]) -> any EffectStage {
        OverlayStage(picture: picture, placement: Placement(parameters), opacity: OverlayFormat.opacity.value(in: parameters))
    }
}

struct OverlayStage: EffectStage {
    let picture: Picture
    let placement: Placement
    let opacity: Double

    func apply(to frame: EffectFrame) -> CIImage {
        var image = picture.image(in: placement.rect(for: picture.size, in: frame.visible))
        if opacity < 1 {
            image = image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)])
        }
        return image.composited(over: frame.image)
    }
}
