import Accelerate
import CRNNoise
import Foundation

/// Шумоподавление RNNoise (48 кГц моно, кадр 480 сэмплов = 10 мс). Любая длина кусков: вход копится
/// до кадра, выход отдаётся той же длины с постоянной задержкой в один кадр (плюс 10 мс внутри RNNoise).
/// Не потокобезопасен: живёт на потоке конвейера.
public final class NoiseSuppressor {
    public static let frameSize = 480
    /// RNNoise работает в масштабе 16-битного звука.
    private static let scale: Float = 32768

    /// 0…1: доля обработанного сигнала в смеси с исходным (исходный задержан так же, как обработанный).
    public var strength: Float = 1

    private let state: OpaquePointer
    private var input: [Float] = []
    private var output: [Float]
    private var frameIn = [Float](repeating: 0, count: NoiseSuppressor.frameSize)
    private var frameOut = [Float](repeating: 0, count: NoiseSuppressor.frameSize)
    /// Исходный предыдущий кадр: RNNoise отдаёт кадр с задержкой на один кадр.
    private var previousDry = [Float](repeating: 0, count: NoiseSuppressor.frameSize)
    /// Вероятность речи в последнем кадре по RNNoise (0…1).
    public private(set) var voiceProbability: Float = 0

    public init() {
        state = rnnoise_create(nil)
        output = [Float](repeating: 0, count: Self.frameSize)
    }

    deinit {
        rnnoise_destroy(state)
    }

    /// Задержка, которую добавляет шумоподавление, с.
    public static let latency: TimeInterval = Double(frameSize * 2) / 48000

    public func process(_ samples: [Float]) -> [Float] {
        input += samples
        while input.count >= Self.frameSize {
            let length = vDSP_Length(Self.frameSize)
            var scale = Self.scale
            vDSP_vsmul(input, 1, &scale, &frameIn, 1, length)
            voiceProbability = rnnoise_process_frame(state, &frameOut, frameIn)
            // выход = обработанный · strength + исходный предыдущий кадр · (1 − strength)
            var wet = strength / Self.scale, dry = 1 - strength
            var mixed = [Float](repeating: 0, count: Self.frameSize)
            vDSP_vsmsma(frameOut, 1, &wet, previousDry, 1, &dry, &mixed, 1, length)
            output += mixed
            previousDry.withUnsafeMutableBufferPointer { dryBuffer in
                input.withUnsafeBufferPointer { source in
                    if let target = dryBuffer.baseAddress, let base = source.baseAddress {
                        target.update(from: base, count: Self.frameSize)
                    }
                }
            }
            input.removeFirst(Self.frameSize)
        }
        let count = min(samples.count, output.count)
        let result = Array(output.prefix(count))
        output.removeFirst(count)
        return result
    }
}
