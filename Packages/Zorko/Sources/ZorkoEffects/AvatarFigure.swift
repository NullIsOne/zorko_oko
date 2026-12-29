import CoreGraphics
import CoreImage.CIFilterBuiltins
import ZorkoCore

/// Аватар с телом, нарисованный для этого кадра: один и тот же рендер идёт и в кадр, и в маску.
struct AvatarFigure {
    /// Чей это аватар.
    let effect: CustomEffect
    /// Прозрачная картинка в координатах кадра, с учётом `AvatarRig.opacity`.
    let image: CIImage
}

/// Человека на этом кадре заменил аватар с телом.
public struct AvatarReplacement: Equatable, Sendable {
    /// 0…1: появляется и гаснет вместе с аватаром.
    public var opacity: Double
    /// На каком расстоянии от камеры считается аватар, м: там, где лицо человека.
    public var distance: Double

    public init(opacity: Double, distance: Double) {
        self.opacity = opacity
        self.distance = distance
    }
}

extension EffectFrame {
    /// Глубины лица нет: обычное расстояние за столом, м.
    static let usualDistance = 1.0

    /// Кадр для цепочки, где человека заменил аватар: маска — силуэт аватара, пока он появляется или гаснет — вместе с
    /// тающей маской человека. Силуэт нужен и глубине: сам аватар в неё не попадает.
    func replacingPerson(with figures: [AvatarFigure], needsSilhouette: Bool) -> EffectFrame {
        guard let rig = avatarRig, !figures.isEmpty else {
            return self
        }
        var frame = self
        frame.figures = figures
        guard needsSilhouette else {
            return frame
        }
        let opacity = min(max(rig.opacity, 0), 1), extent = image.extent
        frame.replacement = AvatarReplacement(opacity: opacity, distance: distance(to: rig.faceRect))
        let black = CIImage(color: .black).cropped(to: extent)
        // Прозрачность аватара — в красный канал.
        let whole = figures.dropFirst().reduce(figures[0].image) { $1.image.composited(over: $0) }
        let silhouette = Self.red(whole, from: CIVector(x: 0, y: 0, z: 0, w: 1)).composited(over: black).cropped(to: extent)
        guard let mask, opacity < 1 else {
            frame.mask = silhouette
            return frame
        }
        let sum = CIFilter.additionCompositing()
        sum.inputImage = Self.red(mask, from: CIVector(x: 1 - opacity, y: 0, z: 0, w: 0))
        sum.backgroundImage = silhouette
        frame.mask = sum.outputImage?.cropped(to: extent) ?? silhouette
        return frame
    }
}

// MARK: - Private

private extension EffectFrame {
    static func red(_ image: CIImage, from weights: CIVector) -> CIImage {
        let none = CIVector(x: 0, y: 0, z: 0, w: 0)
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": weights, "inputGVector": none, "inputBVector": none, "inputAVector": none,
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
    }

    /// Расстояние до середины лица, м: по краям рамки уже волосы и фон. Хватает редкой сетки точек, а считается это на
    /// каждом кадре.
    func distance(to face: CGRect) -> Double {
        guard let depth else {
            return Self.usualDistance
        }
        let steps = 7, point = CGSize(width: 0.5 / Double(depth.width), height: 0.5 / Double(depth.height))
        let points = (0 ..< steps * steps).map { index in
            CGRect(origin: CGPoint(x: face.minX + face.width * (0.25 + 0.5 * Double(index % steps) / Double(steps - 1)),
                                   y: 1 - face.maxY + face.height * (0.25 + 0.5 * Double(index / steps) / Double(steps - 1))),
                   size: point)
        }
        return depth.medianMeters(in: points) ?? Self.usualDistance
    }
}
