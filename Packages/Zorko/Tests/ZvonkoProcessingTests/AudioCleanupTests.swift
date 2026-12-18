import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Чистка звука (шаг 3): автоусиление с ограничителем, RNNoise, шумовой порог.
@Suite struct AudioCleanupTests {
    /// Прогнать `seconds` секунд кусками по 10 мс (480 сэмплов 48 кГц) и вернуть весь выход.
    func run(seconds: Double, _ make: (Int) -> [Float], through process: ([Float]) -> [Float]) -> [Float] {
        var output: [Float] = []
        for index in 0 ..< Int((seconds / 0.01).rounded()) {
            output += process(make(index))
        }
        return output
    }

    /// Сначала 0,5 с тихой комнаты (−80 dBFS), потом тон: так, как начинается речь после паузы.
    func voice(rmsDB: Float, index: Int) -> [Float] {
        index < 50 ? SyntheticAudio.noise(amplitude: 0.000_17, duration: 0.01, seed: UInt64(index + 1)).samples
            : sine(rmsDB: rmsDB, index: index)
    }

    func sine(rmsDB: Float, index: Int) -> [Float] {
        SyntheticAudio.sine(frequency: 300, amplitude: SyntheticAudio.sineAmplitude(rmsDB: rmsDB), duration: 0.01,
                            startFrame: index * 480).samples
    }

    func rms(_ samples: some Collection<Float>) -> Float { AudioLevelMeter.measure(Array(samples)).rmsDB }
    func peak(_ samples: [Float]) -> Float { samples.map(abs).max() ?? 0 }

    /// Тихий источник (−40 dBFS) поднимается к цели −20 dBFS без клиппинга.
    @Test func autoGainBringsQuietSineToTarget() {
        let gain = AutoGain()
        let out = run(seconds: 6, { voice(rmsDB: -40, index: $0) }, through: { gain.process($0) })
        #expect(abs(rms(out.suffix(48000)) - -20) < 1.5)
        #expect(peak(out) <= AutoGain.ceiling + 1e-6)
    }

    /// Kinect без усиления: голос −58 dBFS тоже доводится до нормы (запас усиления 40 dB).
    @Test func autoGainLiftsKinectLevel() {
        let gain = AutoGain()
        let out = run(seconds: 10, { voice(rmsDB: -58, index: $0) }, through: { gain.process($0) })
        #expect(abs(rms(out.suffix(48000)) - -20) < 2)
    }

    /// Громкий источник (−3 dBFS, пики почти 0 dBFS) не клиппирует: ограничитель держит −1 dBFS.
    @Test func autoGainNeverClips() {
        let gain = AutoGain()
        let out = run(seconds: 3, { voice(rmsDB: -3, index: $0) }, through: { gain.process($0) })
        #expect(peak(out) <= AutoGain.ceiling + 1e-6)
        // Громкое убавляется (не больше чем на 10 dB): −3 → около −13 dBFS.
        #expect(rms(out.suffix(48000)) < -12)
    }

    /// Постоянный тихий шум не «раздувается»: усиление подстраивается только по сигналу над шумом.
    @Test func autoGainDoesNotPumpNoise() {
        let gain = AutoGain()
        let out = run(seconds: 4, { SyntheticAudio.noise(amplitude: 0.0017, duration: 0.01, seed: UInt64($0 + 1)).samples },
                      through: { gain.process($0) })
        #expect(rms(out.suffix(48000)) < -50)
    }

    /// RNNoise заметно снижает белый шум.
    @Test func rnnoiseReducesWhiteNoise() {
        let suppressor = NoiseSuppressor()
        let noise = { (index: Int) in SyntheticAudio.noise(amplitude: 0.05, duration: 0.01, seed: UInt64(index + 1)).samples }
        let input = run(seconds: 2, noise, through: { $0 })
        let out = run(seconds: 2, noise, through: { suppressor.process($0) })
        #expect(out.count == input.count)
        #expect(rms(input.suffix(48000)) - rms(out.suffix(48000)) > 10)
    }

    /// Сила 0 в паузе (VAD RNNoise — не речь): исходный не подмешивается, шум подавлен так же, как при силе 1 —
    /// иначе подмес проносил бы мимо шумоподавления шум микрофона и гул.
    @Test func rnnoiseStrengthZeroSuppressesPauses() {
        let noise = { (index: Int) in SyntheticAudio.noise(amplitude: 0.05, duration: 0.01, seed: UInt64(index + 1)).samples }
        let input = run(seconds: 2, noise, through: { $0 })
        let weak = NoiseSuppressor()
        weak.strength = 0
        let full = NoiseSuppressor()
        let weakOut = run(seconds: 2, noise, through: { weak.process($0) })
        let fullOut = run(seconds: 2, noise, through: { full.process($0) })
        // На белом шуме VAD RNNoise изредка видит «речь» — там подмес проходит; раньше при силе 0 было 0 dB.
        #expect(rms(input.suffix(48000)) - rms(weakOut.suffix(48000)) > 6)
        #expect(abs(rms(weakOut.suffix(48000)) - rms(fullOut.suffix(48000))) < 2)
    }

    /// Сила 0 на речи — исходный звук, задержанный на два кадра.
    @Test(.enabled(if: AVSpeechSynthesisVoice(language: "ru-RU") != nil, "нужен русский голос синтеза речи"))
    @MainActor
    func rnnoiseStrengthZeroKeepsSpeechDry() async throws {
        let speech = try #require(await FarFieldSpeech.speech("Проверка подмеса исходного звука на речи."))
        let suppressor = NoiseSuppressor()
        suppressor.strength = 0
        var out: [Float] = []
        var voiced: [Range<Int>] = []
        for start in stride(from: 0, to: speech.count - 480, by: 480) {
            out += suppressor.process(Array(speech[start ..< start + 480]))
            if suppressor.voiceProbability >= NoiseSuppressor.speechProbability {
                voiced.append(start ..< start + 480)
            }
        }
        let delay = NoiseSuppressor.frameSize * 2
        // Выход через два кадра — исходный этого кадра с долей подмеса по VAD следующего: берём кадры, где речь
        // и в этом, и в следующем (подмес открыт полностью).
        let inner = voiced.filter { range in voiced.contains { $0.lowerBound == range.lowerBound + 480 } }
        #expect(inner.count > 50)
        var worst: Float = 0
        for range in inner where range.upperBound + delay <= out.count {
            for index in range {
                worst = max(worst, abs(out[index + delay] - speech[index]))
            }
        }
        #expect(worst < 1e-3, "наибольшее отличие \(worst)")
    }

    /// Порог: тише порога — через `hold` тишина, громче — звук проходит.
    @Test func noiseGate() {
        let gate = NoiseGate()
        gate.thresholdDB = -50
        let quiet = run(seconds: 1, { sine(rmsDB: -60, index: $0) }, through: { gate.process($0) })
        #expect(rms(quiet.suffix(4800)) <= -89)
        let loud = run(seconds: 0.5, { sine(rmsDB: -30, index: $0) }, through: { gate.process($0) })
        #expect(abs(rms(loud.suffix(4800)) - -30) < 0.5)
    }

    /// Конвейер: громкость источника остаётся как есть (для картинки), после обработки — у цели.
    @Test func pipelineReportsLevelsBeforeAndAfter() {
        var settings = AudioProcessingSettings()
        settings.noiseSuppression = false
        let pipeline = AudioPipeline(settings: settings)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        var levels = AudioLevels.silence
        for index in 0 ..< 600 {
            levels = pipeline.processLevels(AudioChunk(samples: voice(rmsDB: -45, index: index), channelCount: 1,
                                                       sampleRate: 48000))
        }
        #expect(abs(levels.input.envelopeDB - -45) < 1)
        #expect(abs(levels.output.envelopeDB - -20) < 2)
        #expect(abs(rms(sink.samples.suffix(48000)) - -20) < 2)
    }

    @Test func settingsDecodeWithDefaults() throws {
        let decoded = try JSONDecoder().decode(AudioProcessingSettings.self, from: Data(#"{"autoGain":false}"#.utf8))
        #expect(!decoded.autoGain)
        #expect(decoded.noiseSuppression)
        #expect(decoded.targetLevelDB == -20)
        let off = AudioProcessingSettings.off
        #expect(!off.noiseSuppression && !off.autoGain && !off.noiseGate)
    }
}
