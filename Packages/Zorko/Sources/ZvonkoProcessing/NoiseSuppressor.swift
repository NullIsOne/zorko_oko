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
    /// Исходный подмешивается только на речи (VAD RNNoise): в паузах подавление полное, иначе подмес
    /// проносил бы мимо RNNoise шум микрофона и сетевой гул, а усиление поднимало бы их в звонок.
    public var strength: Float = 1

    /// Порог VAD, с которого кадр считается речью и получает подмес исходного.
    public static let speechProbability: Float = 0.5
    /// Подмес исходного гаснет за ~6 кадров (60 мс) после речи; на речь открывается сразу (с плавным
    /// переходом внутри кадра).
    static let dryRelease: Float = 0.15

    private let state: OpaquePointer
    private var input: [Float] = []
    private var output: [Float]
    private var frameIn = [Float](repeating: 0, count: NoiseSuppressor.frameSize)
    private var frameOut = [Float](repeating: 0, count: NoiseSuppressor.frameSize)
    /// Исходный предыдущий кадр: RNNoise отдаёт кадр с задержкой на один кадр.
    private var previousDry = [Float](repeating: 0, count: NoiseSuppressor.frameSize)
    /// Вероятность речи в последнем кадре по RNNoise (0…1).
    public private(set) var voiceProbability: Float = 0
    /// Текущая доля исходного в смеси.
    private var dryWeight: Float = 0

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
            output += mix(length: length)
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

// MARK: - Private

private extension NoiseSuppressor {
    /// выход = обработанный · (1 − d) + исходный предыдущий кадр · d, где d — доля исходного: 1 − strength на речи,
    /// 0 в паузах; внутри кадра d меняется линейно (без щелчков).
    func mix(length: vDSP_Length) -> [Float] {
        let speech = voiceProbability >= Self.speechProbability
        let target = speech ? 1 - min(max(strength, 0), 1) : 0
        let next = target > dryWeight ? target : dryWeight + (target - dryWeight) * Self.dryRelease
        var start = dryWeight
        var step = (next - dryWeight) / Float(Self.frameSize)
        dryWeight = next
        var dry = [Float](repeating: 0, count: Self.frameSize)
        vDSP_vramp(&start, &step, &dry, 1, length)
        // wet = (1 − d) / scale
        var wet = [Float](repeating: 0, count: Self.frameSize)
        var minusOne: Float = -1, one: Float = 1
        vDSP_vsmsa(dry, 1, &minusOne, &one, &wet, 1, length)
        var inverseScale = 1 / Self.scale
        vDSP_vsmul(wet, 1, &inverseScale, &wet, 1, length)
        var mixed = [Float](repeating: 0, count: Self.frameSize)
        vDSP_vmul(frameOut, 1, wet, 1, &mixed, 1, length)
        vDSP_vma(previousDry, 1, dry, 1, mixed, 1, &mixed, 1, length)
        return mixed
    }
}
