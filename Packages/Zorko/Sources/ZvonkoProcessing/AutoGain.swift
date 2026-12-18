import Accelerate
import Foundation
import ZorkoCore

/// Автоусиление с ограничителем: ведёт уровень речи к цели (`targetDB`, RMS) и не даёт пикам выйти за `ceiling`.
///
/// Усиление подстраивается только по громким участкам (речь над шумом), поэтому паузы не «раздуваются» шумом.
/// Пределы: от −10 до +40 dB — хватает поднять Kinect с −55…−60 dBFS. Не потокобезопасен.
public final class AutoGain {
    public var targetDB: Float = -20
    public static let minGainDB: Float = -10
    public static let maxGainDB: Float = 40
    /// Потолок пиков после усиления (−1 dBFS).
    public static let ceiling: Float = 0.89

    /// Текущее усиление, dB.
    public private(set) var gainDB: Float = 0
    private var meter = AudioLevelMeter()
    /// Огибающая ограничителя (множитель ≤ 1).
    private var limiterGain: Float = 1

    public init() {}

    public func process(_ samples: [Float], sampleRate: Double = AudioSinkFormat.sampleRate) -> [Float] {
        guard !samples.isEmpty else {
            return samples
        }
        let chunk = AudioChunk(samples: samples, channelCount: 1, sampleRate: sampleRate)
        let level = meter.process(chunk)
        let blockDB = AudioLevelMeter.measure(samples).rmsDB
        // Подстраиваемся по речи: громче шумового пола на 6 dB и не тишина.
        if blockDB > max(meter.noiseFloorDB + 6, -80) || level.isSpeaking {
            let wanted = min(max(targetDB - blockDB, Self.minGainDB), Self.maxGainDB)
            // Вниз быстро (0,1 с), вверх медленно (1,5 с): без накачки и без перегруза.
            let tau = wanted < gainDB ? 0.1 : 1.5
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
