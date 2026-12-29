import CoreGraphics
import CoreImage.CIFilterBuiltins
import ZorkoCore

/// Рисует аватар по мимике: 2D-спрайты или 3D-голова. Реализации — в модулях своих форматов (0.8d, 0.8e).
public protocol AvatarRenderer: Sendable {
    /// У персонажа есть тело: он заменяет человека целиком, а не только голову.
    var hasBody: Bool { get }
    /// Прозрачная картинка аватара в координатах кадра размером `size`; nil — кадр ещё не готов. Лицо аватара
    /// ставится в `rig.faceRect`; `rig.opacity` применяет общий слой.
    func render(_ rig: AvatarRig, size: CGSize) -> CIImage?
}

public extension AvatarRenderer {
    var hasBody: Bool { false }
}

/// Формат модели аватара (спрайты с `avatar.json`, USDZ, glTF, VRM): загружает модель и отдаёт рендер. Мимику
/// запрашивает и накладывает аватар на кадр общий слой.
public protocol AvatarFormat: EffectFormat {
    func makeRenderer(_ resources: [String: Data]) throws -> any AvatarRenderer
}

public extension AvatarFormat {
    /// Уши и плечи аватара выходят за человека: по маске его бы обрезало.
    var supportsArea: Bool { false }
    var isAvatar: Bool { true }

    func load(_ resources: [String: Data]) throws -> any EffectContent {
        AvatarContent(renderer: try makeRenderer(resources))
    }
}

/// Загруженный аватар: место в цепочке эффектов, общее для 2D и 3D.
struct AvatarContent: EffectContent, EffectStage {
    static let scale = EffectParameter(id: "scale", title: "Размер", range: 0.5 ... 2, defaultValue: 1)

    let renderer: any AvatarRenderer
    /// Во сколько раз аватар крупнее лица.
    var scale = 1.0

    var capabilities: EffectCapabilities { .avatarRig }
    var parameters: [EffectParameter] { [Self.scale] }
    var replacesPerson: Bool { renderer.hasBody }

    func stage(parameters: [String: Double]) -> any EffectStage {
        AvatarContent(renderer: renderer, scale: Self.scale.value(in: parameters))
    }

    /// Лица нет — кадр как есть.
    func apply(to frame: EffectFrame) -> CIImage {
        figure(in: frame)?.composited(over: frame.image) ?? frame.image
    }

    func figure(in frame: EffectFrame) -> CIImage? {
        let extent = frame.image.extent
        guard var rig = frame.avatarRig, rig.opacity > 0 else {
            return nil
        }
        rig.faceRect = scaled(rig.faceRect)
        rig.slowPose = rig.slowPose.map { AvatarRig.Pose(faceRect: scaled($0.faceRect), roll: $0.roll) }
        guard var avatar = renderer.render(rig, size: extent.size) else {
            return nil
        }
        if rig.opacity < 1 {
            let fade = CIFilter.colorMatrix()
            fade.inputImage = avatar
            fade.aVector = CIVector(x: 0, y: 0, z: 0, w: rig.opacity)
            avatar = fade.outputImage ?? avatar
        }
        return avatar.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }
}

// MARK: - Private

private extension AvatarContent {
    /// Рамка лица с учётом «Размера»: растёт от середины.
    func scaled(_ face: CGRect) -> CGRect {
        face.insetBy(dx: face.width * (1 - scale) / 2, dy: face.height * (1 - scale) / 2)
    }
}
