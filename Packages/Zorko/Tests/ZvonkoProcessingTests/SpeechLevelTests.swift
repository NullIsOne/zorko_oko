import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Громкость для приватности в такт речи: после чистки, «говорит» и пики — только на речи по VAD RNNoise.
/// Телевизор или музыка за стеной не анимируют картинку при любой силе шумоподавления и без чистки.
@MainActor
@Suite struct SpeechLevelTests {
    static let rate = 48000.0

    /// «Музыка»: аккорд с ударами дважды в секунду и шумовым «барабаном».
    func music(seconds: Double) -> [Float] {
        var noise = SyntheticAudio.noise(amplitude: 0.15, duration: seconds, sampleRate: Self.rate, seed: 21).samples
        for index in noise.indices {
            let t = Double(index) / Self.rate
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let chord = [220.0, 277.2, 329.6, 440].reduce(0.0) { $0 + sin(2 * .pi * $1 * t) } * 0.04 * (0.6 + 0.4 * exp(-beat * 6))
            noise[index] = Float(chord) + noise[index] * Float(exp(-beat * 30))
        }
        return noise
    }

    /// Шум с колыханием громкости три раза в секунду (вентилятор, улица, шум за стеной).
    func swellingNoise(seconds: Double) -> [Float] {
        let noise = SyntheticAudio.noise(amplitude: 0.1, duration: seconds, sampleRate: Self.rate, seed: 22).samples
        return noise.indices.map { noise[$0] * Float(0.5 + 0.5 * sin(2 * .pi * 3 * Double($0) / Self.rate)) }
    }

    static var settings: [AudioProcessingSettings] {
        var full = AudioProcessingSettings()
        full.echoCancellation = false
        full.beamMode = .off
        var zero = full
        zero.suppressionStrength = 0
        return [full, zero, .off]
    }

    /// Доля кусков (после первой полусекунды), где громкость для картинки «говорит», и были ли пики над огибающей.
    func run(_ signal: [Float], settings: AudioProcessingSettings) -> (speaking: Double, peaks: Bool) {
        let pipeline = AudioPipeline(settings: settings)
        var speaking = 0, total = 0, peaks = false
        for (index, start) in stride(from: 0, to: signal.count - 480, by: 480).enumerated() {
            let levels = pipeline.processLevels(AudioChunk(samples: Array(signal[start ..< start + 480]), channelCount: 1,
                                                           sampleRate: Self.rate))
            guard index >= 50 else {
                continue
            }
            total += 1
            speaking += levels.speech.isSpeaking ? 1 : 0
            peaks = peaks || levels.speech.peakDB > levels.speech.envelopeDB + SpeechDriveMargin.flashDB
        }
        return (Double(speaking) / Double(max(total, 1)), peaks)
    }

    @Test func backgroundDoesNotAnimate() {
        for settings in Self.settings {
            for signal in [music(seconds: 4), swellingNoise(seconds: 4)] {
                let result = run(signal, settings: settings)
                #expect(result.speaking == 0, "«говорит» \(result.speaking), сила \(settings.suppressionStrength)")
                #expect(!result.peaks)
            }
        }
    }

    @Test(.enabled(if: AVSpeechSynthesisVoice(language: "ru-RU") != nil, "нужен русский голос синтеза речи"))
    func speechAnimates() async throws {
        let speech = try #require(await FarFieldSpeech.speech("Привет, это проверка анимации в такт речи."))
        for settings in Self.settings {
            let result = run(speech.map { $0 * 0.5 }, settings: settings)
            #expect(result.speaking > 0.5, "«говорит» \(result.speaking), сила \(settings.suppressionStrength)")
            #expect(result.peaks)
        }
    }
}

/// Порог вспышки из `SpeechDrive` (картинка): пик выше огибающей на столько dB.
enum SpeechDriveMargin {
    static let flashDB: Float = 6
}
