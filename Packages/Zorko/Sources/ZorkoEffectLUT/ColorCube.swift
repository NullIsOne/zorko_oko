import Accelerate
import CoreImage.CIFilterBuiltins
import ZorkoEffects

/// Куб цвета для `CIColorCubeWithColorSpace`: RGBA, вход 0…1, красный меняется быстрее всего.
struct ColorCube: Equatable {
    /// Во столько точек на сторону пересчитываются кривые 1D.
    static let curvesDimension = 64

    let dimension: Int
    let rgba: [Float]
    /// Тот же куб без изменения цвета — для силы эффекта.
    private let identity: [Float]

    init(dimension: Int, rgb: [Float]) {
        self.dimension = dimension
        rgba = Self.rgba(rgb)
        identity = Self.rgba(Self.nodes(dimension) { red, green, blue in
            let last = Float(dimension - 1)
            return (Float(red) / last, Float(green) / last, Float(blue) / last)
        })
    }

    /// Значения R, G, B во всех узлах куба по порядку.
    static func nodes(_ dimension: Int, _ color: (Int, Int, Int) -> (Float, Float, Float)) -> [Float] {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 3)
        for blue in 0 ..< dimension {
            for green in 0 ..< dimension {
                for red in 0 ..< dimension {
                    let (r, g, b) = color(red, green, blue)
                    values.append(r)
                    values.append(g)
                    values.append(b)
                }
            }
        }
        return values
    }

    /// Куб с силой эффекта: 0 — без изменений, 1 — LUT целиком. Так сила не стоит отдельного прохода на кадр.
    func data(strength: Double) -> Data {
        guard strength < 1 else {
            return rgba.withUnsafeBytes { Data($0) }
        }
        var amount = Float(max(strength, 0))
        let mixed = [Float](unsafeUninitializedCapacity: rgba.count) { output, count in
            if let destination = output.baseAddress {
                vDSP_vintb(identity, 1, rgba, 1, &amount, destination, 1, vDSP_Length(rgba.count))
            }
            count = rgba.count
        }
        return mixed.withUnsafeBytes { Data($0) }
    }
}

// MARK: - Private

private extension ColorCube {
    /// RGB → RGBA с обрезкой до 0…1 и непрозрачностью 1.
    static func rgba(_ rgb: [Float]) -> [Float] {
        let nodes = rgb.count / 3
        return [Float](unsafeUninitializedCapacity: nodes * 4) { output, count in
            var low: Float = 0, high: Float = 1
            rgb.withUnsafeBufferPointer { input in
                if let source = input.baseAddress, let destination = output.baseAddress {
                    for channel in 0 ..< 3 {
                        vDSP_vclip(source + channel, 3, &low, &high, destination + channel, 4, vDSP_Length(nodes))
                    }
                    vDSP_vfill(&high, destination + 3, 4, vDSP_Length(nodes))
                }
            }
            count = nodes * 4
        }
    }
}

/// Шаг LUT: цвет каждого пикселя — по кубу. Значения кадра берутся как есть (sRGB): конвейер работает без
/// управления цветом, поэтому лишних преобразований нет.
struct LUTStage: EffectStage {
    let dimension: Int
    let data: Data

    func apply(to frame: EffectFrame) -> CIImage {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = frame.image
        filter.cubeDimension = Float(dimension)
        filter.cubeData = data
        filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        return filter.outputImage ?? frame.image
    }
}
