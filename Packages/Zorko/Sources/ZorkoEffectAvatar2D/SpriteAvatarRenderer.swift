import CoreImage
import ZorkoCore
import ZorkoEffectImage
import ZorkoEffects

/// Собирает персонажа из слоёв графом Core Image: у каждого слоя одно преобразование сразу в точки кадра, поэтому
/// картинки не теряют резкость на промежуточных шагах.
struct SpriteAvatarRenderer: AvatarRenderer {
    /// Слой в координатах холста с началом внизу слева, как у Core Image.
    fileprivate struct Layer {
        var driver: AvatarDescription.Driver?
        var frames: [Picture?]
        var center: CGPoint
        var size: CGSize?
        var gaze: CGPoint
        var brow: Double
        var depth: Double
        var isBody: Bool
    }

    /// Холст → кадр.
    struct Placement {
        var scale: Double
        var transform: CGAffineTransform
    }

    /// Насколько персонаж с телом может отстать от человека, в размерах лица: дальше он идёт следом без задержки.
    static let maximumLag = 0.3
    /// Наклон головы у персонажа с телом, если в описании не сказано иначе: доля настоящего и предел в градусах.
    static let bodyTilt = 0.6
    static let bodyMaximumTilt = 18.0

    /// Основание шеи человека ниже середины лица, в высотах лица: когда голову наклоняют, это место почти не движется.
    static let neckBase = 0.7

    /// Где голова поворачивается относительно тела, в координатах холста с началом внизу слева.
    let neck: CGPoint
    let hasBody: Bool
    private let face: CGRect
    /// Основание шеи человека на холсте: по нему стоит тело.
    private let base: CGPoint
    private let tilt: Double
    /// Радианы; nil — предела нет.
    private let maximumTilt: Double?
    private let layers: [Layer]

    init(_ description: AvatarDescription, pictures: [String: Picture]) {
        let height = description.canvas[1], box = description.face
        face = CGRect(x: box[0], y: height - box[1] - box[3], width: box[2], height: box[3])
        base = CGPoint(x: face.midX, y: face.midY - face.height * Self.neckBase)
        neck = description.neck.map { CGPoint(x: $0[0], y: height - $0[1]) } ?? base
        hasBody = description.layers.contains { $0.attach == .body }
        tilt = description.tilt ?? (hasBody ? Self.bodyTilt : 1)
        maximumTilt = (description.maxTilt ?? (hasBody ? Self.bodyMaximumTilt : nil)).map { $0 * .pi / 180 }
        layers = description.layers.map { layer in
            Layer(driver: layer.driver, frames: layer.images.map { $0.flatMap { pictures[$0] } },
                  center: CGPoint(x: layer.at[0], y: height - layer.at[1]),
                  size: layer.size.map { CGSize(width: $0[0], height: $0[1]) },
                  gaze: layer.gaze.map { CGPoint(x: $0[0], y: $0[1]) } ?? .zero,
                  brow: layer.brow ?? 0, depth: layer.depth ?? 0,
                  isBody: layer.attach == .body)
        }
    }

    func render(_ rig: AvatarRig, size: CGSize) -> CIImage? {
        guard let (head, body) = placements(rig, size: size) else {
            return nil
        }
        var result = CIImage.empty()
        for layer in layers {
            guard let picture = Self.picture(of: layer, rig) else {
                continue
            }
            let own = layer.size ?? picture.size
            let shift = CGAffineTransform(
                translationX: layer.center.x - own.width / 2 + layer.depth * sin(rig.yaw) + layer.gaze.x * rig.gaze.x,
                y: layer.center.y - own.height / 2 + layer.depth * sin(rig.pitch) + layer.gaze.y * rig.gaze.y
                    + layer.brow * rig.browRaise
            )
            let placement = layer.isBody ? body : head
            result = picture.image(size: own, transform: shift.concatenating(placement.transform), scale: placement.scale)
                .composited(over: result)
        }
        return result
    }

    /// Где стоят голова и тело; nil — лица нет.
    func placements(_ rig: AvatarRig, size: CGSize) -> (head: Placement, body: Placement)? {
        guard let seen = facePlacement(rig.pose, size: size),
              let slow = facePlacement(rig.slowPose ?? rig.pose, size: size) else {
            return nil
        }
        // Голова без тела закрывает настоящую, поэтому стоит точно на лице.
        guard hasBody else {
            var pose = rig.pose
            pose.roll = shownTilt(pose.roll)
            return facePlacement(pose, size: size).map { ($0, $0) }
        }
        // Место тела — по настоящему наклону: когда человек наклоняет голову, лицо уходит вбок, а основание шеи
        // остаётся на месте.
        let quick = base.applying(seen.transform), late = base.applying(slow.transform)
        let lag = CGPoint(x: late.x - quick.x, y: late.y - quick.y)
        let limit = Self.maximumLag * seen.scale * sqrt(face.width * face.height)
        let share = min(limit / max(hypot(lag.x, lag.y), limit), 1)
        let place = CGPoint(x: quick.x + lag.x * share, y: quick.y + lag.y * share)
        let body = Self.placement(of: base, at: place, scale: slow.scale, roll: 0)
        // Голова стоит на шее тела и того же размера: между ними нечему разойтись.
        return (Self.placement(of: neck, at: neck.applying(body.transform), scale: slow.scale, roll: shownTilt(rig.roll)), body)
    }

    /// Наклон, который видно: слабее настоящего и плавно упирается в предел.
    func shownTilt(_ roll: Double) -> Double {
        let soft = roll * tilt
        return maximumTilt.map { $0 * tanh(soft / $0) } ?? soft
    }
}

// MARK: - Private

private extension SpriteAvatarRenderer {
    /// Лицо холста — на лицо кадра, с наклоном; nil — лица нет.
    func facePlacement(_ pose: AvatarRig.Pose, size: CGSize) -> Placement? {
        let target = CGRect(x: pose.faceRect.minX * size.width, y: pose.faceRect.minY * size.height,
                            width: pose.faceRect.width * size.width, height: pose.faceRect.height * size.height)
        guard target.width > 0, target.height > 0 else {
            return nil
        }
        // Рамка лица в кадре дышит по форме, а персонаж — нет: масштаб один на обе оси.
        let scale = sqrt(target.width * target.height / (face.width * face.height))
        return Self.placement(of: CGPoint(x: face.midX, y: face.midY), at: CGPoint(x: target.midX, y: target.midY),
                              scale: scale, roll: pose.roll)
    }

    /// Точка холста — в точку кадра, наклон — вокруг неё.
    static func placement(of point: CGPoint, at place: CGPoint, scale: Double, roll: Double) -> Placement {
        Placement(scale: scale, transform: CGAffineTransform(translationX: -point.x, y: -point.y)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(rotationAngle: roll))
            .concatenating(CGAffineTransform(translationX: place.x, y: place.y)))
    }

    /// Картинка слоя для этой мимики; nil — слой сейчас пустой.
    static func picture(of layer: Layer, _ rig: AvatarRig) -> Picture? {
        let open = switch layer.driver {
        case .mouth: rig.mouthOpen
        case .leftEye: rig.leftEyeOpen
        case .rightEye: rig.rightEyeOpen
        case nil: 0.0
        }
        return layer.frames[min(max(Int(open * Double(layer.frames.count)), 0), layer.frames.count - 1)]
    }
}
