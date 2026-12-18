import Accelerate
import Foundation
import os
import ZorkoCore

/// Звуковой конвейер: кусок от источника → громкость → моно → 48 кГц → вывод (`AudioSink`). Дальше
/// (шаги 3–8 этапа 0.3) сюда встают луч, шумо- и эхоподавление, автоусиление и смена голоса.
///
/// Вызывается на рабочем потоке источника (не на потоке реального времени). Замок держится только на время
/// обработки куска, на главный поток ничего не ждёт.
public final class AudioPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = AudioLevelMeter()
    private var resampler: AudioResampler?
    private var lockedSink: (any AudioSink)?

    public init() {}

    /// Куда уходит звук; nil — только громкость (вывод не выбран или ещё не готов).
    public var sink: (any AudioSink)? {
        get { lock.withLock { lockedSink } }
        set { lock.withLock { lockedSink = newValue } }
    }

    /// Обработать кусок и вернуть громкость до обработки (её же берут эффекты картинки).
    @discardableResult
    public func process(_ chunk: AudioChunk) -> AudioLevel {
        lock.withLock {
            let level = meter.process(chunk)
            guard let sink = lockedSink else {
                return level
            }
            let output = resample(AudioMix.mono(chunk), rate: chunk.sampleRate)
            output.withUnsafeBufferPointer { sink.write($0) }
            return level
        }
    }

    /// Источник сменился: громкость, шумовой пол и ресемплер — заново.
    public func reset() {
        lock.withLock {
            meter.reset()
            resampler = nil
        }
    }
}

// MARK: - Private

private extension AudioPipeline {
    /// Под `lock`.
    func resample(_ mono: [Float], rate: Double) -> [Float] {
        if resampler?.inputRate != rate {
            resampler = AudioResampler(inputRate: rate)
        }
        return resampler?.process(mono) ?? mono
    }
}

/// Сведение каналов.
public enum AudioMix {
    /// Среднее всех каналов: моно той же длины в сэмплах на канал.
    public static func mono(_ chunk: AudioChunk) -> [Float] {
        let channels = chunk.channelCount
        let frames = chunk.frameCount
        guard channels > 1 else {
            return Array(chunk.samples.prefix(frames))
        }
        return [Float](unsafeUninitializedCapacity: frames) { output, count in
            guard let out = output.baseAddress else {
                count = 0
                return
            }
            chunk.samples.withUnsafeBufferPointer { input in
                guard let base = input.baseAddress else {
                    return
                }
                vDSP_vclr(out, 1, vDSP_Length(frames))
                for channel in 0 ..< channels {
                    vDSP_vadd(base + channel, vDSP_Stride(channels), out, 1, out, 1, vDSP_Length(frames))
                }
                var scale = 1 / Float(channels)
                vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(frames))
            }
            count = frames
        }
    }
}
