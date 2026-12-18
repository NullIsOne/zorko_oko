import Foundation
import Testing
import ZorkoCore
import ZvonkoOutput
import ZvonkoProcessing
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Проигрыватель без колонок: запоминает, что дали, и доигрывает по команде.
final class FakeSoundCheckPlayer: SoundCheckPlaying, @unchecked Sendable {
    private let lock = NSLock()
    private var lockedPlayed: [[Float]] = []
    private var lockedFinish: (@Sendable () -> Void)?
    private var lockedStops = 0

    var played: [[Float]] { lock.withLock { lockedPlayed } }
    var stops: Int { lock.withLock { lockedStops } }

    func play(_ samples: [Float], onFinish: @escaping @Sendable () -> Void) throws {
        lock.withLock {
            lockedPlayed.append(samples)
            lockedFinish = onFinish
        }
    }

    func stop() {
        let finish = lock.withLock {
            lockedStops += 1
            defer { lockedFinish = nil }
            return lockedFinish
        }
        finish?()
    }

    func finish() {
        let finish = lock.withLock {
            defer { lockedFinish = nil }
            return lockedFinish
        }
        finish?()
    }
}

@MainActor
@Suite struct SoundCheckTests {
    func push(_ pipeline: AudioPipeline, seconds: Double) {
        for index in 0 ..< Int(seconds * 50) {
            pipeline.process(SyntheticAudio.sine(amplitude: 0.3, startFrame: index * 960))
        }
    }

    /// Набрали 5 с — запись заканчивается сама и сразу играет; доиграла — «Ещё раз».
    @Test func recordsUpToFiveSecondsThenPlays() async {
        let pipeline = AudioPipeline(settings: .off)
        let player = FakeSoundCheckPlayer()
        let check = SoundCheck(pipeline: pipeline, player: player)
        check.start()
        #expect(check.state == .recording(remaining: 5))
        push(pipeline, seconds: 7)
        #expect(await eventuallyAudio { check.state == .playing })
        #expect(player.played.map(\.count) == [240_000])
        #expect(pipeline.recorder == nil)

        player.finish()
        #expect(await eventuallyAudio { check.state == .finished })
    }

    /// «Стоп» во время записи — проигрываем то, что успели.
    @Test func stopEarlierPlaysWhatWasRecorded() async {
        let pipeline = AudioPipeline(settings: .off)
        let player = FakeSoundCheckPlayer()
        let check = SoundCheck(pipeline: pipeline, player: player)
        check.start()
        push(pipeline, seconds: 1)
        check.stop()
        #expect(check.state == .playing)
        #expect(player.played.map(\.count) == [48000])

        // «Стоп» при проигрывании — молчим, конец старого проигрывания ничего не ломает.
        check.stop()
        #expect(check.state == .finished)
        check.start()
        #expect(check.isBusy)
    }

    /// Звука не было — так и говорим, проигрывать нечего.
    @Test func noSound() {
        let player = FakeSoundCheckPlayer()
        let check = SoundCheck(pipeline: AudioPipeline(settings: .off), player: player)
        check.start()
        check.stop()
        #expect(check.state == .failed(SoundCheck.noSoundMessage))
        #expect(player.played.isEmpty)
    }
}
