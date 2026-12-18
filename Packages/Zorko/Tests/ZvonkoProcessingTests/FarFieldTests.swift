import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Профиль «дальний микрофон» (Kinect в паре метров): тихая речь с шумом комнаты не превращается в обрывки.
@MainActor
@Suite struct FarFieldTests {
    static let text = "Привет, это проверка дальнего микрофона. Я сижу далеко и говорю обычным голосом. Раз, два, три, четыре, пять."

    final class Collect: AudioSink, @unchecked Sendable {
        var samples: [Float] = []
        let deviceName = "test"
        var isConnected: Bool { true }
        func connectIfNeeded() -> Bool { true }
        func write(_ samples: UnsafeBufferPointer<Float>) { self.samples += samples }
        var isListened: Bool? { nil }
        var stats: AudioSinkStats { AudioSinkStats() }
        func disconnect() {}
    }

    /// Через конвейер кусками по 10 мс: Kinect — 4 одинаковых канала 16 кГц, иначе моно 48 кГц.
    func run(_ input: [Float], kinect: Bool, settings: AudioProcessingSettings = AudioProcessingSettings()) -> [Float] {
        let pipeline = AudioPipeline(settings: settings)
        let sink = Collect()
        pipeline.sink = sink
        let rate = kinect ? 16000.0 : 48000.0
        let source = kinect ? FarFieldSpeech.resample(input, from: 48000, to: 16000) : input
        let channels = kinect ? 4 : 1
        let step = Int(rate / 100)
        for start in stride(from: 0, to: source.count - step, by: step) {
            var samples = [Float](repeating: 0, count: step * channels)
            for index in 0 ..< step {
                for channel in 0 ..< channels {
                    samples[index * channels + channel] = source[start + index]
                }
            }
            pipeline.process(AudioChunk(samples: samples, channelCount: channels, sampleRate: rate))
        }
        #expect(pipeline.isFarField == kinect)
        return sink.samples
    }

    /// Речь −55 dBFS с шумом комнаты −62 dBFS и отражениями: с профилем Kinect слова целые и громкие, в паузах тихо.
    /// Без профиля (как было) RNNoise принимает тихую речь за шум — заметная часть слогов срезана.
    @Test(.enabled(if: AVSpeechSynthesisVoice(language: "ru-RU") != nil, "нужен русский голос синтеза речи"))
    func quietSpeechStaysWhole() async throws {
        let speech = try #require(await FarFieldSpeech.speech(Self.text))
        let clean = speech + [Float](repeating: 0, count: 24000)
        let input = FarFieldSpeech.farField(clean, speechDB: -55, noiseDB: -62)

        var settings = AudioProcessingSettings()
        settings.noiseGate = true // для Kinect порог не работает, даже если включён
        let far = FarFieldSpeech.damage(clean: clean, output: run(input, kinect: true, settings: settings))
        #expect(far.cutFraction < 0.05, "\(far)")
        #expect(far.gaps <= 2, "\(far)")
        #expect(far.speechDB > -28, "\(far)")
        #expect(far.pausesDB < -30, "\(far)")

        let near = FarFieldSpeech.damage(clean: clean, output: run(input, kinect: false))
        #expect(near.cutFraction > far.cutFraction * 2 && near.gaps > far.gaps, "ближний путь: \(near), дальний: \(far)")
    }

    /// Нормализатор: тихое поднимает медленно, громкое опускает сразу — пики не выше цели.
    @Test func normalizerRisesSlowlyFallsAtOnce() {
        let normalizer = LevelNormalizer()
        let quiet = [Float](repeating: 0.001, count: 480) // −60 dBFS
        _ = normalizer.process(quiet)
        #expect(abs(normalizer.gainDB - 40) < 0.5)
        let loud = [Float](repeating: 0.25, count: 480) // −12 dBFS
        let out = normalizer.process(loud)
        #expect(normalizer.gainDB == 0)
        #expect(out.map(abs).max() ?? 0 <= 0.26)
        // Огибающая спадает на 2 dB в секунду: через 4 с она −20 dBFS, усиление +2 dB.
        for _ in 0 ..< 400 {
            _ = normalizer.process(quiet)
        }
        #expect(abs(normalizer.gainDB - 2) < 0.2)
    }
}
