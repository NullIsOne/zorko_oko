import Foundation
import Observation
import ZorkoCore
import ZvonkoProcessing

/// Принимает звук от источника на его потоке и прогоняет через `AudioPipeline`. Громкость наружу —
/// не чаще `levelInterval`, чтобы не дёргать главный поток на каждый кусок.
public final class AudioProcessor: AudioSourceOutput, @unchecked Sendable {
    public static let levelInterval: TimeInterval = 1.0 / 30

    public let pipeline: AudioPipeline

    private let lock = NSLock()
    private var lastLevelAt: TimeInterval = -.infinity
    private var lockedOnLevel: (@Sendable (AudioLevel) -> Void)?

    public init(pipeline: AudioPipeline = AudioPipeline()) {
        self.pipeline = pipeline
    }

    /// Громкость; вызывается на потоке источника.
    public var onLevel: (@Sendable (AudioLevel) -> Void)? {
        get { lock.withLock { lockedOnLevel } }
        set { lock.withLock { lockedOnLevel = newValue } }
    }

    public func push(_ chunk: AudioChunk) {
        let level = pipeline.process(chunk)
        let callback = lock.withLock { () -> (@Sendable (AudioLevel) -> Void)? in
            guard chunk.time - lastLevelAt >= Self.levelInterval || chunk.time < lastLevelAt else {
                return nil
            }
            lastLevelAt = chunk.time
            return lockedOnLevel
        }
        callback?(level)
    }

    public func sourceChanged() {
        pipeline.reset()
        let callback = lock.withLock { () -> (@Sendable (AudioLevel) -> Void)? in
            lastLevelAt = -.infinity
            return lockedOnLevel
        }
        callback?(.silence)
    }
}

/// Громкость для панели, окна «Звук» и (через приложение) для эффектов картинки. На главном потоке.
@MainActor @Observable
public final class AudioController {
    public private(set) var level = AudioLevel.silence

    /// Громкость для связки с картинкой (шаг 7); на главном потоке.
    @ObservationIgnored public var onLevel: ((AudioLevel) -> Void)?

    @ObservationIgnored public let processor: AudioProcessor

    public init(processor: AudioProcessor = AudioProcessor()) {
        self.processor = processor
        processor.onLevel = { [weak self] level in
            Task { @MainActor in
                self?.levelChanged(level)
            }
        }
    }
}

// MARK: - Private

private extension AudioController {
    func levelChanged(_ newLevel: AudioLevel) {
        if newLevel != level {
            level = newLevel
        }
        onLevel?(newLevel)
    }
}
