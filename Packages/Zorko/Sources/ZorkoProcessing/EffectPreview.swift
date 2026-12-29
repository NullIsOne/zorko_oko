import CoreGraphics
import ZorkoCore
import ZorkoEffects

/// Превью эффекта до применения: снимок кадра, каким его сейчас видят собеседники, и он же с новым эффектом сверху.
public struct EffectPreview: Sendable {
    public static let width = 480
    public static let height = 270

    public let original: CGImage
    public let result: CGImage

    /// Рендер двух кадров своим обработчиком: в кадр звонка ничего не попадает. Вызывать не на главном потоке.
    public static func make(_ effect: LoadedEffect, on captured: CapturedFrame, mirrored: Bool = false) -> EffectPreview? {
        let processor = EffectProcessor()
        var configuration = captured.configuration
        var frame = captured.frame
        // Лица на снимке нет — аватар всё равно показываем: спокойное лицо в середине кадра.
        frame.avatarRig = frame.avatarRig ?? neutralRig(aspect: Double(frame.width) / Double(frame.height))
        guard let original = image(processor, frame, configuration, mirrored: mirrored) else {
            return nil
        }
        if effect.isAvatar {
            // Новый аватар выключит прежний.
            configuration.customEffects.effects.removeAll(where: \.isAvatar)
        }
        configuration.customEffects.effects.append(effect)
        guard let result = image(processor, frame, configuration, mirrored: mirrored) else {
            return nil
        }
        return EffectPreview(original: original, result: result)
    }
}

// MARK: - Private

private extension EffectPreview {
    static func neutralRig(aspect: Double) -> AvatarRig {
        let height = 0.3, width = height / aspect
        return AvatarRig(faceRect: CGRect(x: 0.5 - width / 2, y: 0.45, width: width, height: height))
    }

    static func image(_ processor: EffectProcessor, _ frame: VideoFrame, _ configuration: EffectsConfiguration,
                      mirrored: Bool) -> CGImage? {
        processor.render(frame, configuration: configuration, to: .hd720).flatMap {
            PreviewImage.make(from: $0, width: width, height: height, mirrored: mirrored)
        }
    }
}
