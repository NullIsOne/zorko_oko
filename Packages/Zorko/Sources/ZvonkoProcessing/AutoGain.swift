import Accelerate
import Foundation
import ZorkoCore

/// Автоусиление с ограничителем: ведёт уровень речи к цели (`targetDB`, RMS) и не даёт пикам выйти за `ceiling`.
///
/// Усиление подстраивается только по громким участкам (речь над шумом), поэтому паузы не «раздуваются» шумом.
/// Пределы: от −10 до +40 dB — хватает поднять Kinect с −55…−60 dBFS. Не потокобезопасен.
public final class AutoGain {
    /// Как быстро и по чему подстраиваться. Ближний микрофон — быстро; дальний (Kinect в паре метров) — медленно,
    /// только по уверенной речи и без раздувания шума комнаты.
    public struct Profile: Sendable, Equatable {
        /// Постоянные времени вниз и вверх, с.
        public var downTime: Double
        public var upTime: Double
        /// Подстраиваемся по блокам громче шумового пола на столько dB.
        public var speechMarginDB: Float
        /// Предел усиления, dB.
        public var maxGainDB: Float
        /// Шум комнаты после усиления не громче этого уровня (dBFS); nil — без ограничения.
        public var noiseCeilingDB: Float?

        public init(downTime: Double, upTime: Double, speechMarginDB: Float, maxGainDB: Float, noiseCeilingDB: Float?) {
            self.downTime = downTime
            self.upTime = upTime
            self.speechMarginDB = speechMarginDB
            self.maxGainDB = maxGainDB
            self.noiseCeilingDB = noiseCeilingDB
        }

        public static let near = Profile(downTime: 0.1, upTime: 1.5, speechMarginDB: 6, maxGainDB: AutoGain.maxGainDB,
                                         noiseCeilingDB: nil)
        public static let far = Profile(downTime: 0.3, upTime: 1.5, speechMarginDB: 6, maxGainDB: AutoGain.maxGainDB,
                                        noiseCeilingDB: -45)
    }

    public var targetDB: Float = -20
    public var profile = Profile.near
    public static let minGainDB: Float = -10
    public static let maxGainDB: Float = 40
    /// Потолок пиков после усиления (−1 dBFS).
    public static let ceiling: Float = 0.89

    /// Текущее усиление, dB.
    public private(set) var gainDB: Float = 0
    private var meter = AudioLevelMeter()

    /// Оценка шумового пола, по которой подстраивается усиление (для разбора), dBFS.
    public var noiseFloorDB: Float { meter.noiseFloorDB }
    /// Огибающая ограничителя (множитель ≤ 1).
    private var limiterGain: Float = 1

    public init() {}

    /// Порог цифровой тишины: такие куски (вставки джиттер-буфера, выход шумоподавления в паузах) не опускают
    /// оценку шумового пола — иначе шум и остатки шумоподавления после них считаются речью и раздуваются.
    public static let digitalSilenceDB: Float = -85

    /// `voiceProbability` — вероятность речи от шумоподавления (RNNoise) для этого куска: если есть, усиление
    /// подстраивается только по речи (≥ 0,5), в паузах держится. Без неё — по уровню над шумовым полом.
    public func process(_ samples: [Float], sampleRate: Double = AudioSinkFormat.sampleRate,
                        voiceProbability: Float? = nil) -> [Float] {
        guard !samples.isEmpty else {
            return samples
        }
        let chunk = AudioChunk(samples: samples, channelCount: 1, sampleRate: sampleRate)
        let blockDB = AudioLevelMeter.measure(samples).rmsDB
        let level = blockDB > Self.digitalSilenceDB ? meter.process(chunk) : meter.level
        let isSpeech: Bool
        if let voiceProbability {
            isSpeech = voiceProbability >= 0.5 && blockDB > -80
        } else {
            // Подстраиваемся по речи: громче шумового пола на `speechMarginDB` и не тишина.
            isSpeech = blockDB > max(meter.noiseFloorDB + profile.speechMarginDB, -80) || level.isSpeaking
        }
        if isSpeech {
            var maxGain = profile.maxGainDB
            if let ceiling = profile.noiseCeilingDB, meter.noiseFloorDB > -100 {
                // Шум комнаты не поднимаем выше потолка — иначе после шумоподавления речь тонет в остатках шума.
                maxGain = min(maxGain, max(ceiling - meter.noiseFloorDB, 0))
            }
            let wanted = min(max(targetDB - blockDB, Self.minGainDB), maxGain)
            // Вниз быстрее, вверх медленнее: без накачки и без перегруза.
            let tau = wanted < gainDB ? profile.downTime : profile.upTime
            let k = Float(1 - exp(-chunk.duration / tau))
            gainDB += (wanted - gainDB) * k
        }
        var gain = powf(10, gainDB / 20)
        var output = [Float](repeating: 0, count: samples.count)
        vDSP_vsmul(samples, 1, &gain, &output, 1, vDSP_Length(samples.count))
        return limit(output, sampleRate: sampleRate)
    }

    public func reset() {
        gainDB = 0
        limiterGain = 1
        meter.reset()
    }
}

// MARK: - Private

private extension AutoGain {
    /// Ограничитель по блоку: пик блока выше потолка — множитель сразу падает до нужного, потом медленно
    /// (0,2 с) возвращается к 1. Внутри блока множитель меняется плавно, без щелчков.
    func limit(_ samples: [Float], sampleRate: Double) -> [Float] {
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        let start = limiterGain
        var target = limiterGain
        if peak * target > Self.ceiling {
            target = Self.ceiling / peak
        } else {
            let k = Float(1 - exp(-Double(samples.count) / sampleRate / 0.2))
            target += (1 - target) * k
            target = min(target, peak > 0 ? Self.ceiling / peak : 1)
        }
        limiterGain = target
        // Если множитель растёт, ведём линейно от прежнего; если падает — сразу новый (пик не должен пройти).
        var output = samples
        if target >= start {
            var from = start
            var step = (target - start) / Float(samples.count)
            var ramp = [Float](repeating: 0, count: samples.count)
            vDSP_vramp(&from, &step, &ramp, 1, vDSP_Length(samples.count))
            vDSP_vmul(samples, 1, ramp, 1, &output, 1, vDSP_Length(samples.count))
        } else {
            var gain = target
            vDSP_vsmul(samples, 1, &gain, &output, 1, vDSP_Length(samples.count))
        }
        // Страховка от клиппинга при резких скачках.
        var low = -Self.ceiling, high = Self.ceiling
        vDSP_vclip(output, 1, &low, &high, &output, 1, vDSP_Length(output.count))
        return output
    }
}
