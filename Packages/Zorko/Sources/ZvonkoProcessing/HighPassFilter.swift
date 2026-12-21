import Accelerate
import Foundation
import ZorkoCore

/// Фильтр высоких частот Баттерворта 4-го порядка (два звена biquad, vDSP). Для дальнего микрофона: убирает
/// постоянную составляющую, сетевой гул 50 Гц и низкий шум вентилятора и питания Kinect до того, как их поднимут
/// нормализатор и автоусиление. На 50 Гц ослабляет примерно на 20 dB, речь (от ~100 Гц) почти не трогает.
/// Не потокобезопасен.
public final class HighPassFilter {
    public let cutoff: Double
    public let sampleRate: Double

    private let setup: vDSP_biquad_Setup
    private var delays = [Float](repeating: 0, count: 2 * 2 + 2)

    public init(cutoff: Double = 90, sampleRate: Double = AudioSinkFormat.sampleRate) {
        self.cutoff = cutoff
        self.sampleRate = sampleRate
        // Два звена с добротностями 4-го порядка Баттерворта.
        let coefficients = [0.541_196_1, 1.306_563].flatMap { Self.section(cutoff: cutoff, sampleRate: sampleRate, q: $0) }
        guard let setup = vDSP_biquad_CreateSetup(coefficients, 2) else {
            preconditionFailure("vDSP_biquad_CreateSetup")
        }
        self.setup = setup
    }

    deinit {
        vDSP_biquad_DestroySetup(setup)
    }

    public func process(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else {
            return samples
        }
        var output = [Float](repeating: 0, count: samples.count)
        vDSP_biquad(setup, &delays, samples, 1, &output, 1, vDSP_Length(samples.count))
        return output
    }

    public func reset() {
        delays = [Float](repeating: 0, count: delays.count)
    }

    /// Звено ФВЧ (RBJ): b0, b1, b2, a1, a2, нормировано на a0.
    static func section(cutoff: Double, sampleRate: Double, q: Double) -> [Double] {
        let w0 = 2 * Double.pi * cutoff / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosine = cos(w0)
        let a0 = 1 + alpha
        return [(1 + cosine) / 2 / a0, -(1 + cosine) / a0, (1 + cosine) / 2 / a0, -2 * cosine / a0, (1 - alpha) / a0]
    }
}
