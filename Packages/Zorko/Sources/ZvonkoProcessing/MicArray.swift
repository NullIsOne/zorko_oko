import Accelerate
import Foundation

/// Положение микрофонов массива вдоль горизонтали, м (0 — центр устройства), и скорость звука.
public struct MicArrayGeometry: Sendable, Equatable {
    public let positions: [Double]
    public static let speedOfSound = 343.0

    public init(positions: [Double]) {
        self.positions = positions
    }

    /// Kinect для Xbox 360: 4 микрофона, крайние разнесены на 22,6 см. Порядок — как отдаёт libfreenect
    /// (mic1 — крайний левый). Проверка 0.0: голос слева даёт +8 сэмплов между крайними (предел ~±10 при 16 кГц).
    public static let kinect = MicArrayGeometry(positions: [-0.113, 0.036, 0.076, 0.113])

    /// Задержка прихода звука на микрофон `index` относительно центра для угла `degrees`, в сэмплах:
    /// ближний к источнику микрофон слышит раньше (отрицательная задержка).
    public func arrivalDelay(index: Int, degrees: Double, sampleRate: Double) -> Double {
        -positions[index] * sin(degrees * .pi / 180) / Self.speedOfSound * sampleRate
    }

    /// Предельная задержка между микрофонами `a` и `b`, сэмплов.
    public func maxLag(_ a: Int, _ b: Int, sampleRate: Double) -> Double {
        abs(positions[b] - positions[a]) / Self.speedOfSound * sampleRate
    }
}

/// Дробная задержка: целая часть — сдвигом по истории, дробная — коротким FIR (windowed sinc, окно Блэкмана).
/// Итоговая задержка `delay + baseDelay` сэмплов, где `baseDelay` — постоянная групповая задержка фильтра.
/// Потоковая: хранит хвост прошлых кусков. `delay` — от 0 до `maxDelay`.
public struct FractionalDelay: Sendable {
    public static let taps = 16
    public static let maxDelay = 24
    /// Постоянная часть задержки фильтра, сэмплов.
    public static let baseDelay = Double(taps / 2 - 1)

    public private(set) var delay: Double
    private var integerPart: Int
    private var coefficients: [Float]
    private var history: [Float]

    public init(delay: Double) {
        let clamped = min(max(delay, 0), Double(Self.maxDelay))
        self.delay = clamped
        integerPart = Int(clamped.rounded(.down))
        coefficients = Self.design(fraction: clamped - Double(integerPart))
        history = [Float](repeating: 0, count: Self.historyLength)
    }

    /// Сменить задержку (новые коэффициенты с этого куска).
    public mutating func setDelay(_ newDelay: Double) {
        let clamped = min(max(newDelay, 0), Double(Self.maxDelay))
        guard abs(clamped - delay) > 1e-4 else {
            return
        }
        delay = clamped
        integerPart = Int(clamped.rounded(.down))
        coefficients = Self.design(fraction: clamped - Double(integerPart))
    }

    /// Задержать кусок; длина та же.
    public mutating func process(_ input: [Float]) -> [Float] {
        guard !input.isEmpty else {
            return input
        }
        let extended = history + input
        var output = [Float](repeating: 0, count: input.count)
        // vDSP_conv считает корреляцию: коэффициенты переворачиваем, начало сдвигаем на целую часть задержки.
        let reversed = Array(coefficients.reversed())
        let offset = Self.historyLength - (Self.taps - 1) - integerPart
        extended.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return
            }
            vDSP_conv(base + offset, 1, reversed, 1, &output, 1, vDSP_Length(input.count), vDSP_Length(Self.taps))
        }
        history = Array(extended.suffix(Self.historyLength))
        return output
    }

    static let historyLength = maxDelay + taps - 1

    /// Коэффициенты с задержкой `baseDelay + fraction` (fraction 0…1): sinc по центру окна.
    static func design(fraction: Double) -> [Float] {
        let center = baseDelay + fraction
        var result = [Float](repeating: 0, count: taps)
        var sum = 0.0
        for index in 0 ..< taps {
            let x = Double(index) - center
            let sinc = abs(x) < 1e-9 ? 1 : sin(.pi * x) / (.pi * x)
            let position = min(max((x + Double(taps) / 2) / Double(taps), 0), 1)
            let window = 0.42 - 0.5 * cos(2 * .pi * position) + 0.08 * cos(4 * .pi * position)
            result[index] = Float(sinc * window)
            sum += sinc * window
        }
        // Единичное усиление на низких частотах.
        return result.map { $0 / Float(sum) }
    }
}
