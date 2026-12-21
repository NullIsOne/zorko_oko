import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Эхоподавление (шаг 4): синтетическое эхо — опора с задержкой и затуханием в микрофоне.
@Suite struct EchoCancellerTests {
    static let frame = 480
    /// Эхо приходит в микрофон через 30 мс, вдвое тише (−6 dB).
    static let echoDelay = 1440
    static let echoGain: Float = 0.5

    /// Опора — шум, похожий на звук звонка из динамиков (−20 dBFS).
    func referenceSignal(seconds: Double) -> [Float] {
        SyntheticAudio.noise(amplitude: 0.17, duration: seconds, seed: 7).samples
    }

    func echo(of reference: [Float]) -> [Float] {
        [Float](repeating: 0, count: Self.echoDelay) + reference.dropLast(Self.echoDelay).map { $0 * Self.echoGain }
    }

    func rms(_ samples: some Collection<Float>) -> Float { AudioLevelMeter.measure(Array(samples)).rmsDB }

    /// Через несколько секунд эхо в выходе тише входного больше чем на 15 dB.
    @Test func cancelsSyntheticEcho() {
        let reference = referenceSignal(seconds: 8)
        let mic = echo(of: reference)
        let canceller = EchoCanceller()
        var out: [Float] = []
        for start in stride(from: 0, to: mic.count, by: Self.frame) {
            canceller.pushReference(Array(reference[start ..< start + Self.frame]))
            out += canceller.process(Array(mic[start ..< start + Self.frame]))
        }
        #expect(out.count == mic.count)
        let tail = 96000
        #expect(rms(mic.suffix(tail)) - rms(out.suffix(tail)) > 15)
    }

    /// Голос рядом с микрофоном при эхе остаётся: вычитается только то, что похоже на опору.
    @Test func keepsNearEndVoice() {
        let reference = referenceSignal(seconds: 8)
        let voice = SyntheticAudio.sine(frequency: 220, amplitude: SyntheticAudio.sineAmplitude(rmsDB: -26), duration: 8).samples
        let echoOnly = echo(of: reference)
        let mic = zip(echoOnly, voice).map { $0 + $1 }
        let canceller = EchoCanceller()
        var out: [Float] = []
        for start in stride(from: 0, to: mic.count, by: Self.frame) {
            canceller.pushReference(Array(reference[start ..< start + Self.frame]))
            out += canceller.process(Array(mic[start ..< start + Self.frame]))
        }
        let tail = 96000
        // Остался голос (−26 dBFS), а не эхо (−26 dBFS по уровню, но коррелирует с опорой).
        #expect(rms(out.suffix(tail)) > -34)
    }

    /// Опоры нет — конвейер звук не трогает; опора пошла — эхо вычитается.
    @Test func pipelineUsesReferenceOnlyWhenItFlows() {
        var settings = AudioProcessingSettings.off
        settings.echoCancellation = true
        let pipeline = AudioPipeline(settings: settings)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        let reference = referenceSignal(seconds: 8)
        let mic = echo(of: reference)

        pipeline.processLevels(AudioChunk(samples: Array(mic[0 ..< 480]), channelCount: 1, sampleRate: 48000))
        #expect(!pipeline.isEchoCancelling)
        #expect(sink.samples == Array(mic[0 ..< 480]))

        for start in stride(from: 480, to: mic.count, by: Self.frame) {
            pipeline.pushReference(AudioChunk(samples: Array(reference[start ..< start + Self.frame]), channelCount: 1,
                                              sampleRate: 48000))
            pipeline.processLevels(AudioChunk(samples: Array(mic[start ..< start + Self.frame]), channelCount: 1,
                                              sampleRate: 48000))
        }
        #expect(pipeline.isEchoCancelling)
        #expect(rms(mic.suffix(96000)) - rms(sink.samples.suffix(96000)) > 15)
    }

    /// Опора стерео 44,1 кГц (динамики Mac) приводится к 48 кГц моно, как микрофон.
    @Test func referenceInAnyFormat() {
        var settings = AudioProcessingSettings.off
        settings.echoCancellation = true
        let pipeline = AudioPipeline(settings: settings)
        pipeline.pushReference(SyntheticAudio.sine(sampleRate: 44100, channels: 2))
        #expect(pipeline.isEchoCancelling)

        settings.echoCancellation = false
        pipeline.settings = settings
        #expect(!pipeline.isEchoCancelling)
    }
}
