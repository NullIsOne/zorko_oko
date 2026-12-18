import Accelerate
import Foundation
import os
import ZorkoCore

/// Звуковой конвейер: кусок от источника → моно → громкость. Дальше (шаги 2–8 этапа 0.3) сюда встают
/// ресемплинг до 48 кГц, луч, шумо- и эхоподавление, автоусиление, смена голоса и вывод в микрофон.
///
/// Вызывается на потоке источника. Работа короткая и под своим замком, на главный поток ничего не ждёт.
public final class AudioPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = AudioLevelMeter()

    public init() {}

    /// Обработать кусок и вернуть громкость после него.
    @discardableResult
    public func process(_ chunk: AudioChunk) -> AudioLevel {
        lock.withLock { meter.process(chunk) }
    }

    /// Источник сменился: громкость и шумовой пол считаем заново.
    public func reset() {
        lock.withLock { meter.reset() }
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
