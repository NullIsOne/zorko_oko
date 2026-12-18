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
            for index in 0 ..< Self.frameSize {
                frameIn[index] = input[index] * Self.scale
            }
            input.removeFirst(Self.frameSize)
            voiceProbability = rnnoise_process_frame(state, &frameOut, frameIn)
            let wet = strength, dry = 1 - strength
            for index in 0 ..< Self.frameSize {
                output.append(frameOut[index] / Self.scale * wet + previousDry[index] * dry)
                previousDry[index] = frameIn[index] / Self.scale
            }
        }
        let count = min(samples.count, output.count)
        let result = Array(output.prefix(count))
        output.removeFirst(count)
        return result
    }
}
