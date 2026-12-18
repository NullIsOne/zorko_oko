import Accelerate
import CoreImage.CIFilterBuiltins
import CoreVideo

/// Ночной режим на ИК-картинке Kinect: подавление точек узора проектора (медиана 3×3 и лёгкое размытие),
/// автоуровни по гистограмме, гамма и тонировка вместо серого.
public struct NightEffect: Effect {
    /// Гамма < 1 вытягивает тёмные полутона: ИК в комнате тусклый.
    static let gamma: Double = 0.8
    static let blurSigma: Double = 0.7

    let levels: NightLevels.Levels
    let tint: EffectSettings.NightTint

    public func apply(to image: CIImage, mask _: CIImage?) -> CIImage {
        let extent = image.extent
        let median = CIFilter.median()
        median.inputImage = image
        let despeckled = (median.outputImage ?? image).clampedToExtent()
            .applyingGaussianBlur(sigma: Self.blurSigma).cropped(to: extent)

        let scale = 255 / CGFloat(max(levels.high - levels.low, 1))
        let bias = -CGFloat(levels.low) / 255 * scale
        let stretch = CIFilter.colorMatrix()
        stretch.inputImage = despeckled
        stretch.rVector = CIVector(x: scale, y: 0, z: 0, w: 0)
        stretch.gVector = CIVector(x: 0, y: scale, z: 0, w: 0)
        stretch.bVector = CIVector(x: 0, y: 0, z: scale, w: 0)
        stretch.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
        let clamped = (stretch.outputImage ?? despeckled).applyingFilter("CIColorClamp")

        let gamma = CIFilter.gammaAdjust()
        gamma.inputImage = clamped
        gamma.power = Float(Self.gamma)
        let leveled = gamma.outputImage ?? clamped
        return tinted(leveled).cropped(to: extent)
    }
}

// MARK: - Private

private extension NightEffect {
    func tinted(_ image: CIImage) -> CIImage {
        let bright: CIColor
        switch tint {
        case .gray:
            return image
        case .green:
            bright = CIColor(red: 0.62, green: 1, blue: 0.66)
        case .amber:
            bright = CIColor(red: 1, green: 0.8, blue: 0.48)
        }
        let filter = CIFilter.falseColor()
        filter.inputImage = image
        filter.color0 = CIColor(red: 0, green: 0, blue: 0)
        filter.color1 = bright
        return filter.outputImage ?? image
    }
}

/// Уровни ночной картинки: 1-й и 99-й перцентили яркости, сглаженные во времени, чтобы картинка
/// не «дышала» от кадра к кадру. Гистограмма — vImage.
public final class NightLevels: @unchecked Sendable {
    public struct Levels: Equatable, Sendable {
        public var low: Int
        public var high: Int
    }

    /// Уровни пересчитываются раз в столько кадров (между ними — прежние): гистограмма — главный расход CPU
    /// ночного режима, а уровни и так сглажены во времени.
    static let updateInterval = 4
    static let lowPercentile = 0.01
    static let highPercentile = 0.99
    /// Минимальный разброс, иначе на ровной картинке растягивается шум.
    static let minimumSpread = 24
    /// Доля прежних уровней (пересчёт раз в `updateInterval` кадров).
    static let previousWeight = 0.6

    private var smoothed: (low: Double, high: Double)?
    private var framesSinceUpdate = 0
    private var lastLevels: Levels?

    public init() {}

    public func update(from buffer: CVPixelBuffer) -> Levels {
        framesSinceUpdate += 1
        if let lastLevels, framesSinceUpdate < Self.updateInterval {
            return lastLevels
        }
        framesSinceUpdate = 0
        let levels = smoothedLevels(Self.percentiles(Self.histogram(buffer)))
        lastLevels = levels
        return levels
    }

    func smoothedLevels(_ current: Levels) -> Levels {
        guard let previous = smoothed else {
            smoothed = (Double(current.low), Double(current.high))
            return current
        }
        let weight = Self.previousWeight
        let low = previous.low * weight + Double(current.low) * (1 - weight)
        let high = previous.high * weight + Double(current.high) * (1 - weight)
        smoothed = (low, high)
        return Levels(low: Int(low.rounded()), high: Int(high.rounded()))
    }

    public func reset() {
        smoothed = nil
        lastLevels = nil
        framesSinceUpdate = 0
    }

    /// Каждая какая строка идёт в гистограмму.
    static let rowStep = 4

    /// Гистограмма зелёного канала BGRA (ИК-кадр серый: каналы одинаковые) по каждой `rowStep`-й строке:
    /// для уровней и средней яркости этого хватает, а считать вчетверо меньше.
    static func histogram(_ buffer: CVPixelBuffer) -> [vImagePixelCount] {
        var red = [vImagePixelCount](repeating: 0, count: 256)
        var green = [vImagePixelCount](repeating: 0, count: 256)
        var blue = [vImagePixelCount](repeating: 0, count: 256)
        var alpha = [vImagePixelCount](repeating: 0, count: 256)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let rows = max(1, CVPixelBufferGetHeight(buffer) / rowStep)
        var source = vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer),
                                   height: vImagePixelCount(rows),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
                                   rowBytes: CVPixelBufferGetBytesPerRow(buffer) * rowStep)
        guard source.data != nil else {
            return green
        }
        red.withUnsafeMutableBufferPointer { r in
            green.withUnsafeMutableBufferPointer { g in
                blue.withUnsafeMutableBufferPointer { b in
                    alpha.withUnsafeMutableBufferPointer { a in
                        var channels: [UnsafeMutablePointer<vImagePixelCount>?] = [
                            b.baseAddress, g.baseAddress, r.baseAddress, a.baseAddress,
                        ]
                        _ = vImageHistogramCalculation_ARGB8888(&source, &channels, vImage_Flags(kvImageDoNotTile))
                    }
                }
            }
        }
        return green
    }

    /// Перцентили гистограммы с минимальным разбросом.
    static func percentiles(_ histogram: [vImagePixelCount]) -> Levels {
        let total = histogram.reduce(0, +)
        guard total > 0 else {
            return Levels(low: 0, high: 255)
        }
        let lowTarget = vImagePixelCount(Double(total) * lowPercentile)
        let highTarget = vImagePixelCount(Double(total) * highPercentile)
        var low = 0, high = 255, sum: vImagePixelCount = 0
        var foundLow = false
        for (value, count) in histogram.enumerated() {
            sum += count
            if !foundLow, sum > lowTarget {
                low = value
                foundLow = true
            }
            if sum >= highTarget {
                high = value
                break
            }
        }
        if high - low < minimumSpread {
            high = min(255, low + minimumSpread)
            low = high - minimumSpread
        }
        return Levels(low: low, high: high)
    }
}

/// Средняя яркость кадра 0…1 — для подсказки «Темно — включить ночной режим?».
public enum FrameBrightness {
    public static func average(_ buffer: CVPixelBuffer) -> Double {
        let histogram = NightLevels.histogram(buffer)
        let total = histogram.reduce(0, +)
        guard total > 0 else {
            return 0
        }
        let sum = histogram.enumerated().reduce(0.0) { $0 + Double($1.offset) * Double($1.element) }
        return sum / Double(total) / 255
    }
}
