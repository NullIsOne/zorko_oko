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
}
