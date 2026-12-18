import CSpeexDSP
import Foundation
import ZorkoCore

/// Эхоподавление: из микрофона вычитается то, что играет из динамиков Mac (опорный сигнал). Алгоритм —
/// SpeexDSP MDF (адаптивный фильтр на 200 мс) плюс подавление остаточного эха препроцессором Speex.
/// Работает с любым источником, в том числе Kinect: всё уже приведено к 48 кГц моно.
///
/// Опора приходит со своего потока (`pushReference`) и копится в кольце. На каждый кадр микрофона берётся кадр
/// опоры; кольцо держится коротким (до 50 мс), иначе опора отстанет от эха и фильтр его не найдёт: часы опоры
/// и микрофона разные, лишнее выбрасываем (простая компенсация дрейфа). Кадр — 480 сэмплов (10 мс), выход той же
/// длины, что вход, с постоянной задержкой в один кадр. Не потокобезопасен, кроме `pushReference`.
public final class EchoCanceller {
    public static let frameSize = 480
    public static let filterLength = 9600
    /// Сколько опоры держать в кольце: обычно один кадр, больше `maxReference` — сбрасываем до `targetReference`.
    public static let targetReference = 480
    public static let maxReference = 2400

    private let echo: OpaquePointer
    private let preprocess: OpaquePointer
    private let reference = AudioRingBuffer(capacity: 48000)
    private var input: [Float] = []
    private var output: [Float]
    private var mic = [spx_int16_t](repeating: 0, count: EchoCanceller.frameSize)
    private var play = [spx_int16_t](repeating: 0, count: EchoCanceller.frameSize)
    private var out = [spx_int16_t](repeating: 0, count: EchoCanceller.frameSize)
    private var playFloat = [Float](repeating: 0, count: EchoCanceller.frameSize)

    /// Сколько раз опоры не хватило и сколько выброшено при дрейфе (для отчёта).
    public private(set) var referenceUnderruns = 0
    public private(set) var referenceDropped = 0

    public init() {
        var rate: Int32 = Int32(AudioSinkFormat.sampleRate)
        echo = speex_echo_state_init(Int32(Self.frameSize), Int32(Self.filterLength))
        speex_echo_ctl(echo, SPEEX_ECHO_SET_SAMPLING_RATE, &rate)
        preprocess = speex_preprocess_state_init(Int32(Self.frameSize), rate)
        var off: Int32 = 0
        // Шумоподавление и АРУ делают RNNoise и своё автоусиление дальше по конвейеру, здесь — только эхо.
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_DENOISE, &off)
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_AGC, &off)
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_ECHO_STATE, UnsafeMutableRawPointer(echo))
        output = [Float](repeating: 0, count: Self.frameSize)
    }

    deinit {
        speex_preprocess_state_destroy(preprocess)
        speex_echo_state_destroy(echo)
    }

    /// Задержка, которую добавляет эхоподавление, с.
    public static let latency: TimeInterval = Double(frameSize) / 48000

    /// Опора (что играет из динамиков), моно 48 кГц. Можно звать с другого потока.
    public func pushReference(_ samples: [Float]) {
        reference.write(samples)
    }

    public func process(_ samples: [Float]) -> [Float] {
        input += samples
        while input.count >= Self.frameSize {
            processFrame()
        }
        let count = min(samples.count, output.count)
        let result = Array(output.prefix(count))
        output.removeFirst(count)
        return result
    }

    public func reset() {
        speex_echo_state_reset(echo)
        reference.reset()
        input.removeAll()
        output = [Float](repeating: 0, count: Self.frameSize)
    }
}

// MARK: - Private

private extension EchoCanceller {
    func processFrame() {
        if reference.available > Self.maxReference {
            referenceDropped += reference.discard(keeping: Self.targetReference)
        }
        let got = playFloat.withUnsafeMutableBufferPointer { buffer -> Int in
            guard let base = buffer.baseAddress else {
                return 0
            }
            return reference.read(into: base, frames: Self.frameSize)
        }
        if got < Self.frameSize {
            referenceUnderruns += 1
        }
        for index in 0 ..< Self.frameSize {
            mic[index] = Self.toInt16(input[index])
            play[index] = Self.toInt16(playFloat[index])
        }
        input.removeFirst(Self.frameSize)
        speex_echo_cancellation(echo, mic, play, &out)
        speex_preprocess_run(preprocess, &out)
        for index in 0 ..< Self.frameSize {
            output.append(Float(out[index]) / 32768)
        }
    }

    static func toInt16(_ value: Float) -> spx_int16_t {
        spx_int16_t(max(-32768, min(32767, (value * 32768).rounded())))
    }
}
