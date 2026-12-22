import Foundation
import ZorkoCore

/// Резкие пики громкости — хлопок, стук: пик куска намного выше фона и резко выше прошлого куска. Речь
/// нарастает за десятки миллисекунд и такого скачка за кусок не даёт. Работает по сырому звуку источника:
/// чистка и шумодав хлопок глушат. Нужен, чтобы подтвердить хлопок ладонями звуком.
public struct SoundOnsetDetector: Sendable {
    public struct Settings: Sendable, Equatable {
        /// Пик выше фона (огибающей RMS) на столько дБ.
        public var aboveBackgroundDB: Float = 24
        /// И выше пика прошлого куска на столько дБ.
        public var riseDB: Float = 12
        /// Тише этого пик не считается, dBFS (Kinect без усиления даёт голос на −55…−60, хлопок громче).
        public var minimumPeakDB: Float = -50
        /// Фон догоняет громкость за столько, с.
        public var backgroundTime: TimeInterval = 0.3
        /// Второй пик раньше этого после первого — тот же звук, с.
        public var refractory: TimeInterval = 0.15

        public init() {}
    }

    public let settings: Settings
    private var backgroundDB = AudioLevel.floorDB
    private var previousPeakDB = AudioLevel.floorDB
    private var lastOnset: TimeInterval?
    private var started = false

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Учесть кусок; время начала пика (по часам куска) или nil.
    public mutating func process(_ chunk: AudioChunk) -> TimeInterval? {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else {
            return nil
        }
        let (rmsDB, peakDB) = AudioLevelMeter.measure(chunk.samples)
        defer {
            previousPeakDB = peakDB
            let k = Float(1 - exp(-chunk.duration / settings.backgroundTime))
            backgroundDB = started ? backgroundDB + (rmsDB - backgroundDB) * k : rmsDB
            started = true
        }
        guard started, peakDB >= settings.minimumPeakDB, peakDB >= backgroundDB + settings.aboveBackgroundDB,
              peakDB >= previousPeakDB + settings.riseDB,
              lastOnset.map({ chunk.time - $0 >= settings.refractory }) ?? true else {
            return nil
        }
        lastOnset = chunk.time
        return chunk.time
    }

    public mutating func reset() {
        self = SoundOnsetDetector(settings: settings)
    }
}
