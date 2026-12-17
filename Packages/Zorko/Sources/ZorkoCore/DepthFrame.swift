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
