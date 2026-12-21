import Accelerate
import Foundation
import ZorkoCore

/// Подготовка уровня перед шумоподавлением для дальнего микрофона. RNNoise обучен на речи обычной громкости:
/// тихую речь Kinect издалека (−60…−70 dBFS) он принимает за шум и режет до обрывков. Нормализатор ведёт пики
/// к `targetDB`: огибающая пиков поднимается сразу (без перегруза), опускается медленно (`fallDBPerSecond`),
/// поэтому слоги не «качает». Не потокобезопасен.
public final class LevelNormalizer {
    public var targetDB: Float = -18
    public var fallDBPerSecond: Float = 2
    /// В паузах огибающая спадает медленнее: после хлопка или громкого шума усиление не застрянет внизу,
    /// но и не раздует тишину.
    public var pauseFallDBPerSecond: Float = 0.5
    public var maxGainDB: Float = 40

    /// Огибающая пиков входа, dBFS.
    public private(set) var envelopeDB: Float = -60

    public init() {}

    /// Текущее усиление, dB.
    public var gainDB: Float { min(max(targetDB - envelopeDB, 0), maxGainDB) }

    /// `voiceActive` — шумоподавление слышало речь в прошлом куске; false — усиление в паузе растёт медленно
    /// (`pauseFallDBPerSecond`), чтобы не подавать RNNoise раздутый шум: из него получается «музыкальный» остаток и гудение.
    public func process(_ samples: [Float], sampleRate: Double = AudioSinkFormat.sampleRate,
                        voiceActive: Bool = true) -> [Float] {
        guard !samples.isEmpty else {
            return samples
        }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        let peakDB = 20 * log10f(max(peak, 1e-9))
        let fall = (voiceActive ? fallDBPerSecond : pauseFallDBPerSecond) * Float(Double(samples.count) / sampleRate)
        envelopeDB = max(peakDB, envelopeDB - fall)
        var gain = powf(10, gainDB / 20)
        var output = [Float](repeating: 0, count: samples.count)
        vDSP_vsmul(samples, 1, &gain, &output, 1, vDSP_Length(samples.count))
        return output
    }

    public func reset() {
        envelopeDB = -60
    }
}
