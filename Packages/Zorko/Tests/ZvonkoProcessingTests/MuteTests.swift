import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Мьют «Zvonko Microphone»: в звонок тишина, в распознавание речи звук не отводится.
@Suite(.timeLimit(.minutes(1))) struct MuteTests {
    /// Тон 300 Гц −20 dBFS кусками по 10 мс.
    func feed(_ pipeline: AudioPipeline, seconds: Double, start: Int = 0) {
        let amplitude = SyntheticAudio.sineAmplitude(rmsDB: -20)
        for index in 0 ..< Int(seconds * 100) {
            pipeline.processLevels(SyntheticAudio.sine(frequency: 300, amplitude: amplitude, duration: 0.01,
                                                       startFrame: (start + index) * 480))
        }
    }

    /// Мьют — на выходе тишина той же длины и громкость «в звонок» — тишина; анмьют — снова звук.
    @Test func silenceWhileMuted() {
        let pipeline = AudioPipeline(settings: .off)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        feed(pipeline, seconds: 0.5)
        let before = sink.samples.count
        #expect(AudioLevelMeter.measure(Array(sink.samples.suffix(4800))).rmsDB > -30)

        pipeline.isMuted = true
        feed(pipeline, seconds: 0.5, start: 50)
        let muted = Array(sink.samples[before...])
        #expect(abs(muted.count - 24000) < 64)
        #expect(muted.allSatisfy { $0 == 0 })
        #expect(pipeline.outputLevel.peakDB <= AudioLevel.floorDB)

        pipeline.isMuted = false
        let unmutedStart = sink.samples.count
        feed(pipeline, seconds: 0.5, start: 100)
        #expect(AudioLevelMeter.measure(Array(sink.samples[unmutedStart...].suffix(4800))).rmsDB > -30)
    }

    /// Пока мьют, распознаванию речи звук не отводится (субтитры молчат).
    @Test func speechTapSilentWhileMuted() {
        let pipeline = AudioPipeline(settings: .off)
        let events = TapEvents()
        let tap = SpeechAudioTap { events.append($0) }
        pipeline.speechTap = tap
        pipeline.isMuted = true
        feed(pipeline, seconds: 0.5)
        tap.drain()
        #expect(events.samples.isEmpty)
        pipeline.isMuted = false
        feed(pipeline, seconds: 0.5, start: 50)
        tap.drain()
        #expect(abs(events.samples.count - 8000) < 64)
    }
}
