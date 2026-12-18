import Accelerate
import Foundation
import ZorkoCore

/// Шумовой порог: пока уровень ниже порога дольше `hold`, звук плавно уходит в тишину; выше — плавно
/// возвращается. Не потокобезопасен.
public final class NoiseGate {
    public var thresholdDB: Float = -50
    public static let hold: TimeInterval = 0.2
    public static let attack: TimeInterval = 0.005
    public static let release: TimeInterval = 0.08

    private var quietFor: TimeInterval = 0
    private var gain: Float = 1

    public init() {}

    public var isOpen: Bool { gain > 0.5 }

    public func process(_ samples: [Float], sampleRate: Double = AudioSinkFormat.sampleRate) -> [Float] {
        guard !samples.isEmpty else {
            return samples
        }
        let duration = Double(samples.count) / sampleRate
        let level = AudioLevelMeter.measure(samples).rmsDB
        if level >= thresholdDB {
            quietFor = 0
        } else {
            quietFor += duration
        }
        let target: Float = quietFor >= Self.hold ? 0 : 1
        let tau = target > gain ? Self.attack : Self.release
        let k = Float(1 - exp(-1 / (sampleRate * tau)))
        var output = samples
        // Усиление уже на месте (почти всегда) — одно умножение на весь кусок.
        if abs(target - gain) < 1e-5 {
            gain = target
            var scale = gain
            vDSP_vsmul(samples, 1, &scale, &output, 1, vDSP_Length(samples.count))
            return output
        }
        for index in output.indices {
            gain += (target - gain) * k
            output[index] *= gain
        }
        return output
    }

    public func reset() {
        quietFor = 0
        gain = 1
    }
}
