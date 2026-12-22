import CoreGraphics
import Foundation
import ZorkoCore

/// Общая геометрия кадра для жестов: точки в долях кадра (начало слева сверху), расстояния — в долях высоты.
extension CGPoint {
    /// Расстояние до `other` в долях высоты кадра: x переводится в те же единицы умножением на `aspect`
    /// (ширина кадра к высоте); 1 — сравнить как есть.
    func distance(to other: CGPoint, aspect: Double = 1) -> Double {
        hypot((x - other.x) * aspect, y - other.y)
    }

    /// Середина отрезка до `other`.
    func midpoint(with other: CGPoint) -> CGPoint {
        CGPoint(x: (x + other.x) / 2, y: (y + other.y) / 2)
    }
}

extension HandPose {
    /// Найдена хоть одна точка ладони (запястье или костяшки): у руки без них `palmCenter` стоит в углу кадра.
    var hasPalm: Bool {
        [Joint.wrist, .indexMCP, .middleMCP, .littleMCP].contains { self[$0].isFound }
    }
}
