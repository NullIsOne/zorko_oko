import Accelerate
import Foundation
import os
import ZorkoCore

/// Громкость до и после обработки: «до» — для эффектов картинки и индикатора источника, «после» — что слышит звонок.
public struct AudioLevels: Sendable, Equatable {
    public var input: AudioLevel
    public var output: AudioLevel

    public init(input: AudioLevel, output: AudioLevel) {
        self.input = input
        self.output = output
    }

    public static let silence = AudioLevels(input: .silence, output: .silence)
}

/// Звуковой конвейер: кусок от источника → громкость → моно → 48 кГц → эхоподавление (если есть опора)
/// → шумоподавление RNNoise → автоусиление с ограничителем → шумовой порог → громкость после обработки → вывод
/// (`AudioSink`). Дальше (шаги 6–8 этапа 0.3) сюда встают луч и смена голоса.
///
/// Вызывается на рабочем потоке источника (не на потоке реального времени). Замок держится только на время
/// обработки куска, на главный поток ничего не ждёт. Каждая обработка работает, только когда включена.
public final class AudioPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = AudioLevelMeter()
    private var outputMeter = AudioLevelMeter()
    private var resampler: AudioResampler?
    private var suppressor: NoiseSuppressor?
    private var echo: EchoCanceller?
    private var referenceResampler: AudioResampler?
    private var lastReferenceAt: TimeInterval = -.infinity
    private let autoGain = AutoGain()
    private let gate = NoiseGate()
    private var lockedSink: (any AudioSink)?
    private var lockedSettings: AudioProcessingSettings
    private var lockedOutputLevel = AudioLevel.silence

    public init(settings: AudioProcessingSettings = AudioProcessingSettings()) {
        lockedSettings = settings
    }

    /// Куда уходит звук; nil — только громкость (вывод не выбран или ещё не готов).
    public var sink: (any AudioSink)? {
        get { lock.withLock { lockedSink } }
        set { lock.withLock { lockedSink = newValue } }
    }

    public var settings: AudioProcessingSettings {
        get { lock.withLock { lockedSettings } }
        set {
            lock.withLock {
                if !newValue.noiseSuppression {
                    suppressor = nil
                }
                if !newValue.echoCancellation {
                    echo = nil
                }
                if newValue.autoGain != lockedSettings.autoGain {
                    autoGain.reset()
                }
                lockedSettings = newValue
            }
        }
    }

    /// Опора без звука дольше этого — эхоподавление не работает (нечего вычитать).
    public static let referenceTimeout: TimeInterval = 1

    /// Опора для эхоподавления: что играет из динамиков (запись системного звука). Любая частота и каналы.
    /// Зовётся с потока опоры.
    public func pushReference(_ chunk: AudioChunk) {
        lock.withLock {
            guard lockedSettings.echoCancellation else {
                return
            }
            if referenceResampler?.inputRate != chunk.sampleRate {
                referenceResampler = AudioResampler(inputRate: chunk.sampleRate)
            }
            let mono = AudioMix.mono(chunk)
            let samples = referenceResampler?.process(mono) ?? mono
            let canceller = echo ?? EchoCanceller()
            echo = canceller
            canceller.pushReference(samples)
            lastReferenceAt = ProcessInfo.processInfo.systemUptime
        }
    }

    /// Эхоподавление сейчас работает: включено и опора идёт.
    public var isEchoCancelling: Bool {
        lock.withLock { lockedSettings.echoCancellation && hasFreshReference }
    }

    /// Громкость после обработки (последний кусок).
    public var outputLevel: AudioLevel { lock.withLock { lockedOutputLevel } }

    /// Обработать кусок и вернуть громкость до обработки (её же берут эффекты картинки).
    @discardableResult
    public func process(_ chunk: AudioChunk) -> AudioLevel {
        processLevels(chunk).input
    }

    /// Обработать кусок и вернуть громкость до и после обработки.
    @discardableResult
    public func processLevels(_ chunk: AudioChunk) -> AudioLevels {
        lock.withLock {
            let input = meter.process(chunk)
            var samples = resample(AudioMix.mono(chunk), rate: chunk.sampleRate)
            samples = clean(samples)
            let output = outputMeter.process(AudioChunk(samples: samples, channelCount: 1,
                                                        sampleRate: AudioSinkFormat.sampleRate, time: chunk.time))
            lockedOutputLevel = output
            if let sink = lockedSink {
                samples.withUnsafeBufferPointer { sink.write($0) }
            }
            return AudioLevels(input: input, output: output)
        }
    }

    /// Источник сменился: громкость, шумовой пол, ресемплер и обработки — заново.
    public func reset() {
        lock.withLock {
            meter.reset()
            outputMeter.reset()
            resampler = nil
            suppressor = nil
            echo?.reset()
            autoGain.reset()
            gate.reset()
            lockedOutputLevel = .silence
        }
    }
}

// MARK: - Private

private extension AudioPipeline {
    /// Под `lock`.
    var hasFreshReference: Bool {
        ProcessInfo.processInfo.systemUptime - lastReferenceAt < Self.referenceTimeout
    }

    /// Под `lock`.
    func resample(_ mono: [Float], rate: Double) -> [Float] {
        if resampler?.inputRate != rate {
            resampler = AudioResampler(inputRate: rate)
        }
        return resampler?.process(mono) ?? mono
    }

    /// Под `lock`: шумоподавление → автоусиление → порог, по настройкам.
    func clean(_ input: [Float]) -> [Float] {
        let settings = lockedSettings
        var samples = input
        if settings.echoCancellation, hasFreshReference, let echo {
            samples = echo.process(samples)
        }
        if settings.noiseSuppression {
            let suppressor = self.suppressor ?? NoiseSuppressor()
            self.suppressor = suppressor
            suppressor.strength = Float(settings.suppressionStrength)
            samples = suppressor.process(samples)
        }
        if settings.autoGain {
            autoGain.targetDB = Float(settings.targetLevelDB)
            samples = autoGain.process(samples)
        }
        if settings.noiseGate {
            gate.thresholdDB = Float(settings.gateThresholdDB)
            samples = gate.process(samples)
        }
        return samples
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
