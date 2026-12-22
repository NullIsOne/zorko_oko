import CoreGraphics

/// Карта глубины: миллиметры по строкам, 0 — нет данных (край кадра, «тень» проектора, солнце).
public struct DepthFrame: Sendable, Equatable {
    public static let noValue: UInt16 = 0

    public let width: Int
    public let height: Int
    public let millimeters: [UInt16]

    public init(width: Int, height: Int, millimeters: [UInt16]) {
        precondition(millimeters.count == width * height, "размер глубины не совпадает с массивом")
        self.width = width
        self.height = height
        self.millimeters = millimeters
    }

    public subscript(x: Int, y: Int) -> UInt16 {
        millimeters[y * width + x]
    }
}

public extension DepthFrame {
    /// Медиана глубины в прямоугольнике (доли кадра, начало слева сверху), м; nil — данных нет.
    /// Нули (нет данных) не считаются.
    func medianMeters(in rect: CGRect) -> Double? {
        medianMeters(in: [rect])
    }

    /// Медиана глубины по нескольким прямоугольникам вместе (точки на пересечении считаются дважды), м.
    func medianMeters(in rects: [CGRect]) -> Double? {
        percentileMeters(in: rects, fraction: 0.5)
    }

    /// Глубина, дальше которой `fraction` точек (0,5 — медиана), по прямоугольникам вместе, м.
    func percentileMeters(in rects: [CGRect], fraction: Double) -> Double? {
        var values: [UInt16] = []
        for rect in rects {
            appendValues(in: rect, to: &values)
        }
        guard !values.isEmpty else {
            return nil
        }
        values.sort()
        let index = min(max(Int(Double(values.count) * fraction), 0), values.count - 1)
        return Double(values[index]) / 1000
    }
}

// MARK: - Private

private extension DepthFrame {
    func appendValues(in rect: CGRect, to values: inout [UInt16]) {
        let minX = max(Int((rect.minX * Double(width)).rounded(.down)), 0)
        let maxX = min(Int((rect.maxX * Double(width)).rounded(.up)), width)
        let minY = max(Int((rect.minY * Double(height)).rounded(.down)), 0)
        let maxY = min(Int((rect.maxY * Double(height)).rounded(.up)), height)
        guard minX < maxX, minY < maxY else {
            return
        }
        values.reserveCapacity(values.count + (maxX - minX) * (maxY - minY))
        for y in minY ..< maxY {
            let row = y * width
            for x in minX ..< maxX where millimeters[row + x] != Self.noValue {
                values.append(millimeters[row + x])
            }
        }
    }
}
