import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

@Suite struct AudioResamplerTests {
    /// Частота синуса по пересечениям нуля снизу вверх.
    func frequency(_ samples: [Float], rate: Double) -> Double {
        var crossings = 0
        for index in 1 ..< samples.count where samples[index - 1] < 0 && samples[index] >= 0 {
            crossings += 1
        }
        return Double(crossings) / (Double(samples.count) / rate)
    }

    /// Kinect и вебки дают 16 кГц: на выходе втрое больше сэмплов, частота тона та же.
    @Test func upsamples16kTo48k() {
        let resampler = AudioResampler(inputRate: 16000)
        var output: [Float] = []
        for index in 0 ..< 50 {
            let chunk = SyntheticAudio.sine(frequency: 440, amplitude: 0.5, duration: 0.02, sampleRate: 16000,
                                            startFrame: index * 320)
            output += resampler.process(chunk.samples)
        }
        // 1 с звука → около 48 000 сэмплов (хвост конвертера — доли миллисекунды).
        #expect(abs(output.count - 48000) < 200)
        let steady = Array(output.suffix(24000))
        #expect(abs(frequency(steady, rate: 48000) - 440) < 5)
        #expect(steady.map(abs).max() ?? 0 > 0.45)
    }

    @Test func passthroughAt48k() {
        let resampler = AudioResampler(inputRate: 48000)
        #expect(resampler.isPassthrough)
        #expect(resampler.process([0.1, 0.2, 0.3]) == [0.1, 0.2, 0.3])
    }

    /// Конвейер отдаёт выводу моно 48 кГц из стерео 44,1 кГц, а громкость считает по исходному звуку.
    @Test func pipelineFeedsSink() {
        let pipeline = AudioPipeline(settings: .off)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        var level = AudioLevel.silence
        for index in 0 ..< 50 {
            level = pipeline.process(SyntheticAudio.sine(amplitude: SyntheticAudio.sineAmplitude(rmsDB: -20),
                                                         sampleRate: 44100, channels: 2, startFrame: index * 882))
        }
        #expect(abs(level.envelopeDB - -20) < 0.5)
        #expect(abs(sink.samples.count - 48000) < 200)

        pipeline.sink = nil
        let before = sink.samples.count
        pipeline.process(SyntheticAudio.sine(sampleRate: 44100))
        #expect(sink.samples.count == before)
    }
}
