import Foundation
import Observation
import ZorkoCore
import ZvonkoOutput
import ZvonkoProcessing

/// «Проверить звук» в окне «Звук»: запись того, что уходит в звонок (после всей обработки и смены голоса),
/// до `SoundCheckRecorder.maxDuration` с обратным отсчётом, затем сразу проигрывание в вывод Mac по умолчанию.
/// Запись только в памяти, на диск не попадает.
@MainActor @Observable
public final class SoundCheck {
    public enum State: Equatable, Sendable {
        case idle
        /// Сколько секунд осталось.
        case recording(remaining: TimeInterval)
        case playing
        case finished
        case failed(String)
    }

    public static let pollInterval: Duration = .milliseconds(100)
    public static let noSoundMessage = "Звука нет: микрофон не работает или не выбран"
    public static let playbackFailedMessage = "Не получилось проиграть запись"

    public private(set) var state = State.idle

    @ObservationIgnored private let pipeline: AudioPipeline
    @ObservationIgnored private let player: any SoundCheckPlaying
    @ObservationIgnored private let recorder: SoundCheckRecorder
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Номер проигрывания: конец старого после «Стоп» или «Ещё раз» не трогает новое.
    @ObservationIgnored private var generation = 0

    public init(pipeline: AudioPipeline, player: any SoundCheckPlaying,
                recorder: SoundCheckRecorder = SoundCheckRecorder()) {
        self.pipeline = pipeline
        self.player = player
        self.recorder = recorder
    }

    public var maxDuration: TimeInterval { Double(recorder.capacity) / AudioSinkFormat.sampleRate }

    public var isBusy: Bool {
        switch state {
        case .recording, .playing:
            true
        case .idle, .finished, .failed:
            false
        }
    }

    /// «Проверить звук» и «Ещё раз».
    public func start() {
        reset()
        recorder.start()
        pipeline.recorder = recorder
        state = .recording(remaining: maxDuration)
        let started = ContinuousClock.now
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard let self, !Task.isCancelled else {
                    return
                }
                let elapsed = started.duration(to: .now).seconds
                if recorder.isFull || elapsed >= maxDuration {
                    finishRecording()
                    return
                }
                state = .recording(remaining: max(0, maxDuration - elapsed))
            }
        }
    }

    /// «Стоп»: при записи — закончить раньше и проиграть, при проигрывании — замолчать.
    public func stop() {
        switch state {
        case .recording:
            finishRecording()
        case .playing:
            generation += 1
            player.stop()
            state = .finished
        case .idle, .finished, .failed:
            break
        }
    }

    /// Окно закрыли или звук выключили.
    public func cancel() {
        reset()
        state = .idle
    }
}

// MARK: - Private

private extension SoundCheck {
    func reset() {
        task?.cancel()
        task = nil
        pipeline.recorder = nil
        recorder.stop()
        generation += 1
        player.stop()
    }

    func finishRecording() {
        task?.cancel()
        task = nil
        pipeline.recorder = nil
        let samples = recorder.stop()
        guard !samples.isEmpty else {
            state = .failed(Self.noSoundMessage)
            return
        }
        generation += 1
        let current = generation
        do {
            try player.play(samples) { [weak self] in
                Task { @MainActor in self?.playbackFinished(current) }
            }
            state = .playing
        } catch {
            state = .failed(Self.playbackFailedMessage)
        }
    }

    func playbackFinished(_ finished: Int) {
        guard finished == generation, state == .playing else {
            return
        }
        state = .finished
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
