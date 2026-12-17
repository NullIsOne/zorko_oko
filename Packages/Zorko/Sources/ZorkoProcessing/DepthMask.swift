import Accelerate
import Foundation
import ZorkoCore

/// Маска человека по глубине Kinect: всё ближе порога — человек.
///
/// Дыры (0 — нет данных: «тень» проектора сбоку от силуэта, край кадра, блики) заполняются по соседям:
/// пиксель без данных становится человеком, если среди известных пикселей вокруг больше половины — человек.
/// Потом морфология: открытие убирает одиночные точки, закрытие затягивает щели.
///
/// Вся арифметика — векторами vDSP и vImage, без циклов по пикселям на Swift: пакет в отладочной сборке
/// компилируется без оптимизаций, и циклы по 640×480 отнимали ~200 мс на кадр (замер на звонке 17.12).
public enum DepthMask {
    /// Время шагов маски, с (для журнала).
    public struct Timings: Equatable, Sendable {
        public var threshold: TimeInterval = 0
        public var holes: TimeInterval = 0
        public var morphology: TimeInterval = 0
    }

    /// Окно, по которому заполняются дыры, и размеры морфологии — в пикселях полного кадра 640×480.
    static let holeWindow = 15
    static let openSize = 3
    static let closeSize = 7

    /// `downsample` — во сколько раз уменьшить по каждой стороне (2: 640×480 → 320×240). Маска потом
    /// растягивается и растушёвывается Core Image, а считается вчетверо быстрее.
    public static func make(depth: DepthFrame, thresholdMillimeters: Int, downsample: Int = 1) -> Mask8 {
        makeTimed(depth: depth, thresholdMillimeters: thresholdMillimeters, downsample: downsample).mask
    }

    public static func makeTimed(depth: DepthFrame, thresholdMillimeters: Int,
                                 downsample: Int = 1) -> (mask: Mask8, timings: Timings) {
        var stopwatch = Stopwatch()
        let step = max(downsample, 1)
        let width = depth.width / step, height = depth.height / step
        let millimeters = VectorConvert.floats(depth.millimeters, width: depth.width, height: depth.height, step: step)
        // vDSP.limit: x >= limit ? c : -c.
        let knownSign = vDSP.limit(millimeters, limit: 0.5, withOutputConstant: 1)
        let farSign = vDSP.limit(millimeters, limit: Float(max(thresholdMillimeters, 1)), withOutputConstant: 1)
        // Есть данные и ближе порога: knownSign = 1, farSign = -1 → 255; иначе 0.
        let near = vDSP.multiply(127.5, vDSP.subtract(knownSign, farSign))
        let known = vDSP.multiply(127.5, vDSP.add(1, knownSign))
        var timings = Timings()
        timings.threshold = stopwatch.lap()
        let filled = fillHoles(near: Mask8(width: width, height: height, floats: near),
                               known: Mask8(width: width, height: height, floats: known),
                               window: scaled(holeWindow, step))
        timings.holes = stopwatch.lap()
        let open = scaled(openSize, step), close = scaled(closeSize, step)
        let mask = filled.eroded(open).dilated(open).dilated(close).eroded(close)
        timings.morphology = stopwatch.lap()
        return (mask, timings)
    }

    /// Нечётный размер окна для уменьшенной маски, не меньше 3.
    static func scaled(_ size: Int, _ step: Int) -> Int {
        let value = max(3, size / step)
        return value % 2 == 0 ? value + 1 : value
    }

    /// Пиксели без данных берут решение большинства известных соседей: 2·доля_человека > доля_известных.
    static func fillHoles(near: Mask8, known: Mask8, window: Int = holeWindow) -> Mask8 {
        let nearAverage = near.boxBlurred(window).floats
        let knownAverage = known.boxBlurred(window).floats
        // Целые: 2n > k ⇔ 2n − k − 0,5 ≥ 0. Если известных рядом нет, n = k = 0 и пиксель — фон.
        let vote = vDSP.add(-0.5, vDSP.subtract(vDSP.multiply(2, nearAverage), knownAverage))
        let fill = vDSP.clip(vDSP.limit(vote, limit: 0, withOutputConstant: 255), to: 0 ... 255)
        let unknown = vDSP.add(1, vDSP.multiply(-1 / 255, known.floats))
        let result = vDSP.add(near.floats, vDSP.multiply(fill, unknown))
        return Mask8(width: near.width, height: near.height, floats: result)
    }
}

/// Гибридная маска: глубина надёжна внутри силуэта, а по краю (волосы, наушники, пальцы) её уточняет Vision.
public enum HybridMask {
    /// Ширина краевой полосы, где решает Vision, в пикселях с каждой стороны.
    static let bandRadius = 6

    /// `vision` масштабируется до размера `depth`. `downsample` — во сколько раз маска глубины меньше кадра.
    public static func combine(depth: Mask8, vision: Mask8, downsample: Int = 1) -> Mask8 {
        let vision = vision.scaled(width: depth.width, height: depth.height).floats
        let size = max(1, bandRadius / max(downsample, 1)) * 2 + 1
        // Полоса края: там, где расширение и сужение маски глубины расходятся (0 или 1).
        let band = vDSP.multiply(1 / 255, vDSP.subtract(depth.dilated(size).floats, depth.eroded(size).floats))
        let depthValues = depth.floats
        let result = vDSP.add(depthValues, vDSP.multiply(band, vDSP.subtract(vision, depthValues)))
        return Mask8(width: depth.width, height: depth.height, floats: result)
    }
}

/// Сглаживание маски во времени против мерцания края: новая маска смешивается с прежней.
public final class MaskSmoother: @unchecked Sendable {
    /// Доля прежней маски.
    static let previousWeight: Float = 0.4

    private var previous: Mask8?

    public init() {}

    public func smooth(_ mask: Mask8) -> Mask8 {
        guard let previous, previous.width == mask.width, previous.height == mask.height else {
            self.previous = mask
            return mask
        }
        let current = mask.floats
        // current + (previous − current) · w.
        let blended = vDSP.add(current, vDSP.multiply(Self.previousWeight, vDSP.subtract(previous.floats, current)))
        let result = Mask8(width: mask.width, height: mask.height, floats: blended)
        self.previous = result
        return result
    }

    public func reset() {
        previous = nil
    }
}

/// Секундомер для шагов маски.
struct Stopwatch {
    private var last = ProcessInfo.processInfo.systemUptime

    /// Время с прошлого замера.
    mutating func lap() -> TimeInterval {
        let now = ProcessInfo.processInfo.systemUptime
        defer { last = now }
        return now - last
    }
}
