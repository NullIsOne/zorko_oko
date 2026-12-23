import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Отвод звука для распознавания речи (субтитры).
@Suite(.timeLimit(.minutes(1))) struct SpeechAudioTapTests {
    /// Тон 300 Гц −20 dBFS, 1 с кусками по 10 мс.
    func feed(_ pipeline: AudioPipeline, seconds: Double = 1) {
        let amplitude = SyntheticAudio.sineAmplitude(rmsDB: -20)
        for index in 0 ..< Int(seconds * 100) {
            pipeline.processLevels(SyntheticAudio.sine(frequency: 300, amplitude: amplitude, duration: 0.01,
                                                       startFrame: index * 480))
        }
    }

    /// Отвод получает то же, что уходит в звонок, но 16 кГц: длина втрое меньше, громкость та же.
    @Test func tapGetsProcessedSoundAt16kHz() {
        let pipeline = AudioPipeline(settings: .off)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        let events = TapEvents()
        let tap = SpeechAudioTap { events.append($0) }
        pipeline.speechTap = tap
        feed(pipeline)
        tap.drain()
        let samples = events.samples
        #expect(abs(samples.count - 16000) < 64, "\(samples.count) сэмплов за 1 с")
        let tapLevel = AudioLevelMeter.measure(Array(samples.suffix(8000))).rmsDB
        let callLevel = AudioLevelMeter.measure(Array(sink.samples.suffix(24000))).rmsDB
        #expect(abs(tapLevel - callLevel) < 0.5, "отвод \(tapLevel), звонок \(callLevel) dBFS")
    }

    /// Смена голоса меняет звонок, но не отвод: распознаётся обычный голос.
    @Test func tapIsBeforeVoiceChanger() {
        var settings = AudioProcessingSettings.off
        settings.voiceEnabled = true
        settings.voice.pitch = 5
        let plain = AudioPipeline(settings: .off)
        let changed = AudioPipeline(settings: settings)
        let plainEvents = TapEvents()
        let changedEvents = TapEvents()
        let plainTap = SpeechAudioTap { plainEvents.append($0) }
        let changedTap = SpeechAudioTap { changedEvents.append($0) }
        let plainSink = FakeAudioSink()
        let changedSink = FakeAudioSink()
        plain.sink = plainSink
        changed.sink = changedSink
        plain.speechTap = plainTap
        changed.speechTap = changedTap
        feed(plain)
        feed(changed)
        plainTap.drain()
        changedTap.drain()
        #expect(plainSink.samples != changedSink.samples)
        #expect(plainEvents.samples == changedEvents.samples)
    }

    /// Субтитры выключены (отвода нет) — звонок работает как раньше, ничего не копируется.
    @Test func noTapNoCopies() {
        let pipeline = AudioPipeline(settings: .off)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        let events = TapEvents()
        let tap = SpeechAudioTap { events.append($0) }
        feed(pipeline, seconds: 0.5)
        pipeline.speechTap = tap
        pipeline.speechTap = nil
        feed(pipeline, seconds: 0.5)
        tap.drain()
        #expect(events.all.isEmpty)
        #expect(sink.samples.count == 48000)
    }

    /// Сменился или пропал микрофон (конвейер начат заново) — отвод сообщает о разрыве, потом звук идёт дальше.
    @Test func sourceChangeRestartsTap() {
        let pipeline = AudioPipeline(settings: .off)
        let events = TapEvents()
        let tap = SpeechAudioTap { events.append($0) }
        pipeline.speechTap = tap
        feed(pipeline, seconds: 0.2)
        pipeline.reset()
        feed(pipeline, seconds: 0.2)
        tap.drain()
        let all = events.all
        let restart = all.firstIndex(of: .restart)
        #expect(all.filter { $0 == .restart }.count == 1)
        #expect(restart.map { $0 > 0 && $0 < all.count - 1 } == true)
    }
}

/// События отвода с очереди отвода.
final class TapEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SpeechAudioTap.Event] = []

    var all: [SpeechAudioTap.Event] { lock.withLock { events } }

    var samples: [Float] {
        all.flatMap { event -> [Float] in
            if case let .samples(samples) = event {
                return samples
            }
            return []
        }
    }

    func append(_ event: SpeechAudioTap.Event) {
        lock.withLock { events.append(event) }
    }
}
