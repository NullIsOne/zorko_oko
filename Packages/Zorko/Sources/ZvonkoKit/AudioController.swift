import Foundation
import Observation
import os
import ZorkoCore
import ZvonkoProcessing

/// Принимает звук от источника на его потоке и прогоняет через `AudioPipeline`. Громкость наружу —
/// не чаще `levelInterval`, чтобы не дёргать главный поток на каждый кусок.
public final class AudioProcessor: AudioSourceOutput, @unchecked Sendable {
    public static let levelInterval: TimeInterval = 1.0 / 30

    public let pipeline: AudioPipeline

    private let lock = NSLock()
    private var lastLevelAt: TimeInterval = -.infinity
    private var lockedOnLevel: (@Sendable (AudioLevels) -> Void)?

    public init(pipeline: AudioPipeline = AudioPipeline()) {
        self.pipeline = pipeline
    }

    /// Громкость до и после обработки; вызывается на потоке источника.
    public var onLevel: (@Sendable (AudioLevels) -> Void)? {
        get { lock.withLock { lockedOnLevel } }
        set { lock.withLock { lockedOnLevel = newValue } }
    }

    public func push(_ chunk: AudioChunk) {
        let levels = pipeline.processLevels(chunk)
        let callback = lock.withLock { () -> (@Sendable (AudioLevels) -> Void)? in
            guard chunk.time - lastLevelAt >= Self.levelInterval || chunk.time < lastLevelAt else {
                return nil
            }
            lastLevelAt = chunk.time
            return lockedOnLevel
        }
        callback?(levels)
    }

    public func sourceChanged() {
        pipeline.reset()
        let callback = lock.withLock { () -> (@Sendable (AudioLevels) -> Void)? in
            lastLevelAt = -.infinity
            return lockedOnLevel
        }
        callback?(.silence)
    }
}

/// Громкость для панели, окна «Звук» и (через приложение) для эффектов картинки. На главном потоке.
@MainActor @Observable
public final class AudioController {
    /// Громкость источника, до обработки.
    public private(set) var level = AudioLevel.silence
    /// Громкость после чистки звука — то, что слышит звонок.
    public private(set) var outputLevel = AudioLevel.silence
    /// Откуда звук (массив микрофонов Kinect).
    public private(set) var direction: SoundDirection?
    /// Куда смотрит луч, °; nil — луча нет.
    public private(set) var beam: Double?
    /// Последний резкий пик (часы хоста).
    @ObservationIgnored private var lastOnset: TimeInterval?

    /// Положение головы для луча «за мной»; задаёт приложение с картинкой (Zorko Oko).
    public var headDirection: (any HeadDirectionProvider)? {
        didSet { processor.pipeline.headDirection = headDirection }
    }

    /// Громкость после чистки и автоусиления — для приватности в такт речи (шаг 7): уровень речи у любого
    /// источника одинаковый, Kinect с −58 dBFS тоже пульсирует. На главном потоке.
    @ObservationIgnored public var onLevel: ((AudioLevel) -> Void)?
    /// Резкий пик громкости (хлопок, стук) — время начала по часам хоста; для хлопка ладонями. На главном потоке.
    @ObservationIgnored public var onOnset: ((TimeInterval) -> Void)?

    @ObservationIgnored public let processor: AudioProcessor

    public init(processor: AudioProcessor = AudioProcessor()) {
        self.processor = processor
        self.processing = processor.pipeline.settings
        processor.onLevel = { [weak self] levels in
            Task { @MainActor in
                self?.levelsChanged(levels)
            }
        }
    }

    /// Настройки чистки звука (окно «Звук»): сразу уходят в конвейер.
    public var processing: AudioProcessingSettings {
        didSet {
            if processing != oldValue {
                processor.pipeline.settings = processing
                onProcessingChange?(processing)
            }
        }
    }

    /// Настройки поменялись — сохранить.
    @ObservationIgnored public var onProcessingChange: ((AudioProcessingSettings) -> Void)?

    /// Мьют «Zvonko Microphone»: в звонок идёт тишина (`AudioPipeline.isMuted`). Не сохраняется: после
    /// запуска всегда выключен. Смена — в журнал `audio`.
    public var isMuted = false {
        didSet {
            guard isMuted != oldValue else {
                return
            }
            processor.pipeline.isMuted = isMuted
            Self.log.notice("microphone \(self.isMuted ? "muted: silence to call" : "unmuted", privacy: .public)")
            onMuteChange?(isMuted)
        }
    }

    /// Мьют включили или выключили (субтитры молчат). На главном потоке.
    @ObservationIgnored public var onMuteChange: ((Bool) -> Void)?

    /// Кнопка «Мьют / анмьют» и действие жеста.
    public func toggleMute() {
        isMuted.toggle()
    }
}

// MARK: - Private

private extension AudioController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    func levelsChanged(_ levels: AudioLevels) {
        if levels.input != level {
            level = levels.input
        }
        if levels.output != outputLevel {
            outputLevel = levels.output
        }
        if levels.direction != direction {
            direction = levels.direction
        }
        if levels.beam != beam {
            beam = levels.beam
        }
        if let onset = levels.onset, onset != lastOnset {
            lastOnset = onset
            onOnset?(onset)
        }
        onLevel?(levels.speech)
    }
}
