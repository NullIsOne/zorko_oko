import CoreGraphics

public enum FrameGeometry {
    /// Прямоугольник источника, который после масштабирования целиком заполнит выход
    /// (кадрирование по центру, без полос). Координаты в пикселях источника, целые.
    /// 640×480 → 1280×720: берём 640×360 по центру (y = 60).
    public static func aspectFillCrop(sourceWidth: Int, sourceHeight: Int,
                                      targetWidth: Int, targetHeight: Int) -> CGRect {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return .zero
        }
        // Сравниваем пропорции в целых числах, чтобы не было дрожания на один пиксель.
        let lhs = sourceWidth * targetHeight
        let rhs = targetWidth * sourceHeight
        if lhs == rhs {
            return CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        } else if lhs > rhs {
            // Источник шире выхода: режем по бокам.
            let w = (sourceHeight * targetWidth + targetHeight / 2) / targetHeight
            let x = (sourceWidth - w) / 2
            return CGRect(x: x, y: 0, width: w, height: sourceHeight)
        } else {
            // Источник уже (выше) выхода: режем сверху и снизу.
            let h = (sourceWidth * targetHeight + targetWidth / 2) / targetWidth
            let y = (sourceHeight - h) / 2
            return CGRect(x: 0, y: y, width: sourceWidth, height: h)
        }
    }

    /// Куда в выходе ляжет весь источник с сохранением пропорций (вписывание с полями, без обрезки).
    /// Координаты в пикселях выхода, целые, по центру. 1000×1000 → 1280×720: 720×720 при x = 280.
    public static func aspectFitRect(sourceWidth: Int, sourceHeight: Int,
                                     targetWidth: Int, targetHeight: Int) -> CGRect {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return .zero
        }
        let lhs = sourceWidth * targetHeight
        let rhs = targetWidth * sourceHeight
        if lhs == rhs {
            return CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        } else if lhs > rhs {
            // Источник шире выхода: поля сверху и снизу.
            let h = max((targetWidth * sourceHeight + sourceWidth / 2) / sourceWidth, 1)
            return CGRect(x: 0, y: (targetHeight - h) / 2, width: targetWidth, height: h)
        } else {
            // Источник выше выхода: поля по бокам.
            let w = max((targetHeight * sourceWidth + sourceHeight / 2) / sourceHeight, 1)
            return CGRect(x: (targetWidth - w) / 2, y: 0, width: w, height: targetHeight)
        }
    }

    /// Точка в долях кадра источника → доли кадра выхода с тем же кадрированием, что у картинки (`aspectFillCrop`).
    /// Ось y в той же системе, что у точки (кадрирование по центру симметрично). Может выйти за 0…1, если точка
    /// в обрезанной части.
    public static func outputPoint(_ point: CGPoint, sourceSize: CGSize, targetWidth: Int, targetHeight: Int) -> CGPoint {
        let crop = aspectFillCrop(sourceWidth: Int(sourceSize.width), sourceHeight: Int(sourceSize.height),
                                  targetWidth: targetWidth, targetHeight: targetHeight)
        guard crop.width > 0, crop.height > 0 else {
            return point
        }
        return CGPoint(x: (point.x * sourceSize.width - crop.minX) / crop.width,
                       y: (point.y * sourceSize.height - crop.minY) / crop.height)
    }
}
