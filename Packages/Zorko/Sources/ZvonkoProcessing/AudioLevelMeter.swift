import Accelerate
import Foundation
import ZorkoCore

/// Огибающая громкости и признак «говорит» по кускам звука любого источника.
///
/// Порог речи не абсолютный, а над шумом: Kinect без усиления даёт голос на −55…−60 dBFS, микрофон Mac —
/// на −20…−30, поэтому меряем шумовой пол и считаем речью то, что выше него на `speechMarginDB`.
public struct AudioLevelMeter: Sendable {
    public struct Settings: Sendable, Equatable {
        /// Насколько быстро огибающая догоняет рост и спад громкости, с.
        public var attack: TimeInterval = 0.01
        public var release: TimeInterval = 0.25
        /// Шумовой пол опускается быстро, поднимается медленно (речь не должна сама стать «шумом»).
        public var floorFall: TimeInterval = 0.5
        public var floorRise: TimeInterval = 8
        /// Речь — огибающая выше шумового пола на столько дБ; конец речи — ниже `speechMarginDB − hysteresisDB`.
        public var speechMarginDB: Float = 12
        public var hysteresisDB: Float = 6
        /// Тише этого речь не засчитываем вовсе.
        public var minimumSpeechDB: Float = -75
        /// Речь держится столько после спада, чтобы признак не мигал между словами, с.
        public var hold: TimeInterval = 0.25

        public init() {}
    }

    public let settings: Settings
    public private(set) var level = AudioLevel.silence
    /// Шумовой пол, dBFS.
    public private(set) var noiseFloorDB = AudioLevel.floorDB
    private var quietFor: TimeInterval = 0
    private var started = false

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Учесть кусок и вернуть громкость после него.
    @discardableResult
    public mutating func process(_ chunk: AudioChunk) -> AudioLevel {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else {
            return level
        }
        let (rmsDB, peakDB) = Self.measure(chunk.samples)
        let dt = chunk.duration
        if started {
            let tau = rmsDB > level.envelopeDB ? settings.attack : settings.release
            level.envelopeDB = Self.smooth(level.envelopeDB, toward: rmsDB, dt: dt, tau: tau)
            let floorTau = rmsDB < noiseFloorDB ? settings.floorFall : settings.floorRise
            noiseFloorDB = Self.smooth(noiseFloorDB, toward: rmsDB, dt: dt, tau: floorTau)
        } else {
            started = true
            level.envelopeDB = rmsDB
            noiseFloorDB = rmsDB
        }
        level.peakDB = peakDB
        let brightness = Self.brightness(chunk)
        level.brightness = Self.smooth(level.brightness, toward: brightness, dt: dt, tau: Self.brightnessTime)
        updateSpeech(dt: dt)
        return level
    }

    /// Сглаживание «яркости», с.
    static let brightnessTime: TimeInterval = 0.08

    /// «Яркость» куска по первому каналу: частота переходов через ноль 250…3500 Гц → 0…1.
    public static func brightness(_ chunk: AudioChunk) -> Float {
        let frames = chunk.frameCount
        guard frames > 1 else {
            return 0
        }
        var lastIndex: vDSP_Length = 0
        var crossings: vDSP_Length = 0
        chunk.samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return
            }
            vDSP_nzcros(base, vDSP_Stride(chunk.channelCount), vDSP_Length(frames), &lastIndex, &crossings,
                        vDSP_Length(frames))
        }
        let hertz = Float(crossings) / 2 / Float(chunk.duration)
        return min(max((hertz - 250) / (3500 - 250), 0), 1)
    }

    public mutating func reset() {
        level = .silence
        noiseFloorDB = AudioLevel.floorDB
        quietFor = 0
        started = false
    }

    /// RMS и пик в dBFS по всем каналам сразу.
    public static func measure(_ samples: [Float]) -> (rmsDB: Float, peakDB: Float) {
        var rms: Float = 0
        var peak: Float = 0
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return
            }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(buffer.count))
            vDSP_maxmgv(base, 1, &peak, vDSP_Length(buffer.count))
        }
        return (decibels(rms), decibels(peak))
    }

    public static func decibels(_ amplitude: Float) -> Float {
        guard amplitude > 0 else {
            return AudioLevel.floorDB
        }
        return max(AudioLevel.floorDB, 20 * log10(amplitude))
    }
}

// MARK: - Private

private extension AudioLevelMeter {
    static func smooth(_ value: Float, toward target: Float, dt: TimeInterval, tau: TimeInterval) -> Float {
        guard tau > 0 else {
            return target
        }
        let k = Float(1 - exp(-dt / tau))
        return value + (target - value) * k
    }

    mutating func updateSpeech(dt: TimeInterval) {
        let envelope = level.envelopeDB
        let loud = envelope > settings.minimumSpeechDB
        if !level.isSpeaking {
            if loud, envelope > noiseFloorDB + settings.speechMarginDB {
                level.isSpeaking = true
                quietFor = 0
            }
            return
        }
        if loud, envelope > noiseFloorDB + settings.speechMarginDB - settings.hysteresisDB {
            quietFor = 0
            return
        }
        quietFor += dt
        if quietFor >= settings.hold {
            level.isSpeaking = false
        }
    }
}
