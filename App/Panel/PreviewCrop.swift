import CoreGraphics
import ZorkoCore

/// Доли кадра источника → доли превью. Превью показывает кадр, обрезанный по центру до 16:9, поэтому
/// рамки и точки распознавания (в долях кадра источника) сдвигаются и растягиваются; у зеркального превью
/// они ещё и отражаются по горизонтали.
struct PreviewCrop {
    let inputSize: CGSize
    var mirrored = false

    func point(_ point: CGPoint) -> CGPoint {
        let visible = crop.map { CGPoint(x: (point.x - $0.minX) / $0.width, y: (point.y - $0.minY) / $0.height) } ?? point
        return mirrored ? CGPoint(x: 1 - visible.x, y: visible.y) : visible
    }

    func rect(_ rect: CGRect) -> CGRect {
        var visible = rect
        if let crop {
            visible = CGRect(x: (rect.minX - crop.minX) / crop.width, y: (rect.minY - crop.minY) / crop.height,
                             width: rect.width / crop.width, height: rect.height / crop.height)
        }
        return mirrored ? CGRect(x: 1 - visible.maxX, y: visible.minY, width: visible.width, height: visible.height) : visible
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
