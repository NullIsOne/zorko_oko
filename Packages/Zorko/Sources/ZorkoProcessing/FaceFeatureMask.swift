import CoreGraphics
import CoreImage
import Foundation
import ZorkoCore

/// Маска глаз и рта для мягкой приватности: белые области, через которые поверх силуэта, стилизации
/// и голограммы виден настоящий кадр. Глаза чуть расширены, чтобы было видно и веки; рот открывается
/// по громкости речи, когда ориентиры лица (15 раз в секунду) не успевают за звуком.
public enum FaceFeatureMask {
    /// Во сколько раз расширяем контур глаза вокруг его центра.
    public static let eyeScale: CGFloat = 1.7
    public static let lipsScale: CGFloat = 1.2
    /// Насколько выше становится рот на полной громкости.
    public static let mouthOpenScale: CGFloat = 1.2

    /// Маска размера `size` (пиксели кадра): 1 — глаз или рот. `mouthOpen` 0…1 — громкость речи.
    public static func image(_ features: FaceFeatures, size: CGSize, mouthOpen: Double) -> CIImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else {
            return nil
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        // Белое — видно кадр; при появлении и исчезновении — частично.
        context.setFillColor(gray: CGFloat(min(max(features.opacity, 0), 1)), alpha: 1)
        for eye in [features.leftEye, features.rightEye] {
            fill(context, scaled(eye, x: eyeScale, y: eyeScale * 1.3), size: size)
        }
        let open = 1 + mouthOpenScale * CGFloat(min(max(mouthOpen, 0), 1))
        fill(context, scaled(features.lips, x: lipsScale, y: lipsScale * open), size: size)
        guard let cgImage = context.makeImage() else {
            return nil
        }
        // Мягкий край: без резкой границы между кадром и силуэтом.
        let extent = CGRect(origin: .zero, size: size)
        return CIImage(cgImage: cgImage).clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: extent)
    }

    /// Точки контура, растянутые от их центра.
    public static func scaled(_ points: [CGPoint], x: CGFloat, y: CGFloat) -> [CGPoint] {
        guard !points.isEmpty else {
            return points
        }
        let centerX = points.map(\.x).reduce(0, +) / CGFloat(points.count)
        let centerY = points.map(\.y).reduce(0, +) / CGFloat(points.count)
        return points.map { CGPoint(x: centerX + ($0.x - centerX) * x, y: centerY + ($0.y - centerY) * y) }
    }
}

// MARK: - Private

private extension FaceFeatureMask {
    /// Контур в долях кадра → залитый многоугольник в пикселях (у CGContext начало слева снизу, как у Vision).
    static func fill(_ context: CGContext, _ points: [CGPoint], size: CGSize) {
        guard points.count >= 3 else {
            return
        }
        context.beginPath()
        context.addLines(between: points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
        context.closePath()
        context.fillPath()
    }
}
