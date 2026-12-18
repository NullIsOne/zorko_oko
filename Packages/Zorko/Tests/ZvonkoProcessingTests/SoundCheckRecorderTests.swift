import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Запись для «Проверить звук»: не длиннее 5 с, «Стоп» раньше, ровно то, что уходит в звонок.
@Suite struct SoundCheckRecorderTests {
    func feed(_ recorder: SoundCheckRecorder, seconds: Double) {
        let block = [Float](repeating: 0.1, count: 480)
        for _ in 0 ..< Int(seconds * 100) {
            block.withUnsafeBufferPointer { recorder.append($0) }
        }
    }

    @Test func notLongerThanFiveSeconds() {
        let recorder = SoundCheckRecorder()
        recorder.start()
        feed(recorder, seconds: 7)
        #expect(recorder.isFull)
        #expect(recorder.stop().count == Int(SoundCheckRecorder.maxDuration * AudioSinkFormat.sampleRate))
    }

    @Test func stopEarlier() {
        let recorder = SoundCheckRecorder()
        recorder.start()
        feed(recorder, seconds: 1.5)
        #expect(!recorder.isFull && abs(recorder.duration - 1.5) < 0.001)
        #expect(recorder.stop().count == 72000)
        // После «Стоп» не пишет.
        feed(recorder, seconds: 1)
        #expect(recorder.duration == 0 && !recorder.isRecording)
    }

    /// В запись попадает то же, что получает звонок: после обработки и смены голоса.
    @Test func recordsAfterProcessing() {
        var settings = AudioProcessingSettings.off
        settings.apply(.robot)
        let pipeline = AudioPipeline(settings: settings)
        let sink = FakeAudioSink()
        let recorder = SoundCheckRecorder()
        pipeline.sink = sink
        pipeline.recorder = recorder
        recorder.start()
        var input: [Float] = []
        for index in 0 ..< 50 {
            let chunk = SyntheticAudio.sine(amplitude: 0.3, startFrame: index * 960)
            input += chunk.samples
            pipeline.process(chunk)
        }
        let recorded = recorder.stop()
        #expect(recorded.count == input.count)
        #expect(recorded == sink.samples)
        #expect(recorded != input)
    }
}
