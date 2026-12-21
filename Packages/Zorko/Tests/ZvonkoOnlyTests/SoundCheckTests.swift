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

    /// Проверка для разбора: дольше, без проигрывания, сохраняет сырой вход Kinect (4 канала 16 кГц), то, что ушло
    /// в звонок, и след обработки.
    @Test func analysisSavesRawCallAndTrace() async throws {
        let pipeline = AudioPipeline(settings: AudioProcessingSettings())
        let player = FakeSoundCheckPlayer()
        let check = SoundCheck(pipeline: pipeline, player: player)
        check.start(forAnalysis: true)
        #expect(check.maxDuration == SoundCheck.analysisDuration)
        for index in 0 ..< 100 { // 1 с кусками по 10 мс
            pipeline.process(SyntheticAudio.sine(amplitude: 0.01, duration: 0.01, sampleRate: 16000, channels: 4,
                                                 startFrame: index * 160))
        }
        check.stop()
        #expect(check.state == .finished)
        #expect(player.played.isEmpty)
        #expect(check.canSaveForAnalysis)

        // Обход звеньев (Debug, A/B) доходит до конвейера и попадает в запись для разбора.
        check.bypass = [.directionalGate, .postFilter]
        #expect(pipeline.bypass == [.directionalGate, .postFilter])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = try check.saveForAnalysis(in: directory)
        let raw = try Data(contentsOf: folder.appendingPathComponent("raw-input.wav"))
        #expect(String(decoding: raw.prefix(4), as: UTF8.self) == "RIFF")
        let rawBytes: Int = 44 + 16000 * 4 * 4
        #expect(raw.count == rawBytes)
        let call = try Data(contentsOf: folder.appendingPathComponent("call.wav"))
        let callMinimum: Int = 44 + 40000 * 4
        #expect(call.count > callMinimum)
        let trace = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("trace.json")))
            as? [String: Any]
        #expect((trace?["rawChannels"] as? Int) == 4)
        #expect((trace?["bypass"] as? [String]) == ["directionalGate", "postFilter"])
        let entries = try #require(trace?["trace"] as? [[String: Any]])
        #expect(entries.count == 100)
        let last = try #require(entries.last)
        #expect(last["farField"] as? Bool == true)
        #expect(last["voiceProbability"] != nil)

        // Обычная проверка после неё — сохранять для разбора нечего.
        check.start()
        check.stop()
        #expect(!check.canSaveForAnalysis)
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
