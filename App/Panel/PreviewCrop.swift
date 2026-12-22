import CoreGraphics
import ZorkoCore

/// Доли кадра источника → доли превью. Превью показывает кадр, обрезанный по центру до 16:9, поэтому
/// рамки и точки распознавания (в долях кадра источника) сдвигаются и растягиваются.
struct PreviewCrop {
    let inputSize: CGSize

    func point(_ point: CGPoint) -> CGPoint {
        guard let crop else {
            return point
        }
        return CGPoint(x: (point.x - crop.minX) / crop.width, y: (point.y - crop.minY) / crop.height)
    }

    func rect(_ rect: CGRect) -> CGRect {
        guard let crop else {
            return rect
        }
        return CGRect(x: (rect.minX - crop.minX) / crop.width, y: (rect.minY - crop.minY) / crop.height,
                      width: rect.width / crop.width, height: rect.height / crop.height)
    }
}

// MARK: - Private

private extension PreviewCrop {
    /// Видимая часть кадра источника в его долях; nil — размер кадра ещё неизвестен.
    var crop: CGRect? {
        guard inputSize.width > 0, inputSize.height > 0 else {
            return nil
        }
        let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(inputSize.width), sourceHeight: Int(inputSize.height),
                                                targetWidth: 16, targetHeight: 9)
        return CGRect(x: crop.minX / inputSize.width, y: crop.minY / inputSize.height,
                      width: crop.width / inputSize.width, height: crop.height / inputSize.height)
    }
}
