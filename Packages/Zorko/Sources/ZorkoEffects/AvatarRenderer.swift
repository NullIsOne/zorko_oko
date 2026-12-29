import CoreGraphics
import CoreImage
import ZorkoCore

/// Рисует аватар по мимике: 2D-спрайты или 3D-голова. Реализации — в модулях своих форматов (0.8d, 0.8e).
public protocol AvatarRenderer: Sendable {
    /// Прозрачная картинка аватара в координатах кадра размером `size`; nil — кадр ещё не готов.
    func render(_ rig: AvatarRig, size: CGSize) -> CIImage?
}

/// Формат модели аватара (спрайты с `avatar.json`, USDZ, glTF, VRM): загружает модель и отдаёт рендер. Мимику
/// запрашивает и накладывает аватар на кадр общий слой.
public protocol AvatarFormat: EffectFormat {
    func makeRenderer(_ resources: [String: Data]) throws -> any AvatarRenderer
}

public extension AvatarFormat {
    func load(_ resources: [String: Data]) throws -> any EffectContent {
        AvatarContent(renderer: try makeRenderer(resources))
    }
}

/// Загруженный аватар: место в цепочке эффектов, общее для 2D и 3D.
struct AvatarContent: EffectContent, EffectStage {
    let renderer: any AvatarRenderer

    var capabilities: EffectCapabilities { .avatarRig }

    func stage(parameters _: [String: Double]) -> any EffectStage {
        self
    }

    /// Лица нет — кадр как есть.
    func apply(to frame: EffectFrame) -> CIImage {
        guard let rig = frame.avatarRig, let avatar = renderer.render(rig, size: frame.image.extent.size) else {
            return frame.image
        }
        return avatar.composited(over: frame.image)
    }
}
