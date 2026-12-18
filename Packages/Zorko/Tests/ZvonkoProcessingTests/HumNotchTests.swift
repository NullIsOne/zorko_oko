import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Режекция сетевого гула (дальний микрофон): частота 50/60 Гц определяется по паузам, гармоники гасятся,
/// речь и всё, что не на гармониках, не трогается.
@Suite struct HumNotchTests {
    static let rate = 48000.0

    /// Пауза: шум микрофона −80 dBFS и гармоники сети 2–8 по −70 dBFS.
    func pause(base: Double, seconds: Double, seed: UInt64 = 2) -> [Float] {
        let noise = SyntheticAudio.noise(amplitude: 0.000_17, duration: seconds, sampleRate: Self.rate, seed: seed).samples
        return noise.indices.map { index in
            let t = Double(index) / Self.rate
            let hum = (2 ... 8).reduce(0.0) { $0 + sin(2 * .pi * base * Double($1) * t) } * 0.000_45
            return noise[index] + Float(hum)
        }
    }

    func run(_ notch: HumNotch, _ samples: [Float], isPause: Bool) -> [Float] {
        stride(from: 0, to: samples.count, by: 480).flatMap {
            notch.process(Array(samples[$0 ..< min($0 + 480, samples.count)]), isPause: isPause)
        }
    }

    func tone(_ samples: [Float], at frequency: Double) -> Float {
        let tail = Array(samples.suffix(16384))
        return 10 * log10f(max(HumNotch.goertzelPower(tail, frequency: frequency, sampleRate: Self.rate), 1e-30))
    }

    @Test(arguments: [50.0, 60.0])
    func findsAndRemovesMainsHum(base: Double) {
        let notch = HumNotch()
        let input = pause(base: base, seconds: 1.5)
        let output = run(notch, input, isPause: true)
        #expect(notch.mains == base)
        for harmonic in [2.0, 3, 5, 8] {
            let drop = tone(input, at: base * harmonic) - tone(output, at: base * harmonic)
            #expect(drop > 20, "\(base * harmonic) Гц: −\(drop) dB")
        }
    }

    /// Тишина без гула — режекция не включается и звук не меняется.
    @Test func noHumNoFilter() {
        let notch = HumNotch()
        let quiet = SyntheticAudio.noise(amplitude: 0.000_17, duration: 1.5, sampleRate: Self.rate, seed: 5).samples
        let output = run(notch, quiet, isPause: true)
        #expect(notch.mains == nil)
        #expect(output == quiet)
    }

    /// Включённая режекция не задевает то, что между гармониками, и почти не меняет громкость речи.
    @Test func keepsSpeech() async throws {
        let notch = HumNotch()
        _ = run(notch, pause(base: 50, seconds: 1), isPause: true)
        #expect(notch.mains == 50)
        let between = (0 ..< 48000).map { index -> Float in
            let t = Double(index) / Self.rate
            return Float(0.1 * sin(2 * .pi * 225 * t) + 0.1 * sin(2 * .pi * 1000 * t))
        }
        let filtered = run(notch, between, isPause: false)
        #expect(abs(tone(filtered, at: 225) - tone(between, at: 225)) < 0.5)
        #expect(abs(tone(filtered, at: 1000) - tone(between, at: 1000)) < 0.2)
        let hasVoice = AVSpeechSynthesisVoice(language: "ru-RU") != nil
        if hasVoice, let speech = await FarFieldSpeech.speech("Проверка речи после режекции гула.") {
            let out = run(notch, speech, isPause: false)
            let change = AudioLevelMeter.measure(out).rmsDB - AudioLevelMeter.measure(speech).rmsDB
            #expect(abs(change) < 1, "речь изменилась на \(change) dB")
        }
    }
}
