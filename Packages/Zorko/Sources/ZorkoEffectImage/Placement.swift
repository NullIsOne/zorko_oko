import CoreGraphics
import ZorkoEffects

/// Где в кадре картинка: подгонка пропорций, масштаб и место.
struct Placement: Equatable, Sendable {
    /// Номера — значения в `effect.json`: порядок не менять.
    enum Fit: Int, CaseIterable, Sendable {
        case whole
        case fill
        case stretch

        var title: String {
            switch self {
            case .whole: "Целиком"
            case .fill: "Заполнить"
            case .stretch: "Растянуть"
            }
        }
    }

    static let fit = EffectParameter(id: "fit", title: "Подгонка", options: Fit.allCases.map(\.title))
    static let scale = EffectParameter(id: "scale", title: "Размер", range: 0.05 ... 2, defaultValue: 1)
    /// 0 — вплотную к левому (нижнему) краю, 1 — к правому (верхнему), 0,5 — по центру.
    static let x = EffectParameter(id: "x", title: "По горизонтали", range: 0 ... 1, defaultValue: 0.5)
    static let y = EffectParameter(id: "y", title: "По вертикали", range: 0 ... 1, defaultValue: 0.5)
    static let parameters = [fit, scale, x, y]

    var fit = Fit.whole
    var scale: CGFloat = 1
    var x: CGFloat = 0.5
    var y: CGFloat = 0.5

    /// Прямоугольник картинки в целых пикселях; `area` — видимая часть кадра, y снизу.
    func rect(for picture: CGSize, in area: CGRect) -> CGRect {
        let horizontal = area.width / picture.width, vertical = area.height / picture.height
        let factors: (CGFloat, CGFloat) = switch fit {
        case .whole: (min(horizontal, vertical), min(horizontal, vertical))
        case .fill: (max(horizontal, vertical), max(horizontal, vertical))
        case .stretch: (horizontal, vertical)
        }
        let width = max((picture.width * factors.0 * scale).rounded(), 1)
        let height = max((picture.height * factors.1 * scale).rounded(), 1)
        return CGRect(x: (area.minX + (area.width - width) * x).rounded(), y: (area.minY + (area.height - height) * y).rounded(),
                      width: width, height: height)
    }
}

extension Placement {
    init(_ values: [String: Double]) {
        fit = Fit(rawValue: Int(Self.fit.value(in: values))) ?? .whole
        scale = Self.scale.value(in: values)
        x = Self.x.value(in: values)
        y = Self.y.value(in: values)
    }
}
