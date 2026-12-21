import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Узкий луч Kinect: delay-and-sum плюс постфильтр по согласованности фаз. Два источника по отдельности —
/// спереди и 60° вбок: сбоку на речи должно быть тише хотя бы на 10–12 dB, спереди — почти без потерь.
@MainActor
@Suite struct SpatialPostFilterTests {
    static let rate = 16000.0
    let geometry = MicArrayGeometry.kinect

    /// Моно-источник с направления `degrees` на 4 микрофона (каналы чередуются).
    func array(_ source: [Float], from degrees: Double) -> [Float] {
        let channels = (0 ..< 4).map {
            BeamTests.delayed(source, by: 20 + geometry.arrivalDelay(index: $0, degrees: degrees, sampleRate: Self.rate))
        }
        var samples = [Float](repeating: 0, count: source.count * 4)
        for frame in source.indices {
            for channel in 0 ..< 4 {
                samples[frame * 4 + channel] = channels[channel][frame]
            }
        }
        return samples
    }

    /// Луч прямо и постфильтр (`spread` nil — без него), кусками по 10 мс; уровень без первой половины секунды.
    func level(_ interleaved: [Float], spread: Float?) -> Float {
        let beam = Beamformer(geometry: geometry, sampleRate: Self.rate)
        let post = SpatialPostFilter(geometry: geometry, sampleRate: Self.rate)
        post.beamDelay = Int((beam.latency * Self.rate).rounded())
        post.spread = spread ?? 1
        var out: [Float] = []
        for start in stride(from: 0, to: interleaved.count / 4 - 160, by: 160) {
            let chunk = AudioChunk(samples: Array(interleaved[start * 4 ..< (start + 160) * 4]), channelCount: 4,
                                   sampleRate: Self.rate)
            let beamed = beam.process(chunk)
            out += spread == nil ? beamed : post.process(chunk, beam: beamed)
        }
        return AudioLevelMeter.measure(Array(out.dropFirst(8000))).rmsDB
    }

    @Test(.enabled(if: AVSpeechSynthesisVoice(language: "ru-RU") != nil, "нужен русский голос синтеза речи"))
    func sideSpeechIsMuchQuieter() async throws {
        let speech48 = try #require(await FarFieldSpeech.speech("Привет, это проверка направленного микрофона. Сосед сбоку тише."))
        let speech = FarFieldSpeech.resample(speech48, from: 48000, to: Self.rate)
        let front = array(speech, from: 0), side = array(speech, from: 60)
        // Без постфильтра delay-and-sum на речи сбоку почти не глушит.
        let plain = level(front, spread: nil) - level(side, spread: nil)
        // Узкий луч (ширина 0) и средний (ширина 0,2).
        let narrow = level(front, spread: 1.5) - level(side, spread: 1.5)
        let medium = level(front, spread: 2) - level(side, spread: 2)
        #expect(narrow >= 12, "узкий: \(narrow) dB, без постфильтра \(plain) dB")
        #expect(medium >= 10, "средний: \(medium) dB")
        // Спереди почти без потерь, говорящий чуть в стороне (10°) — тоже.
        #expect(abs(level(front, spread: 1.5) - level(front, spread: nil)) < 1)
        let offCenter = level(front, spread: 1.5) - level(array(speech, from: 10), spread: 1.5)
        #expect(offCenter < 2.5, "10° в стороне: −\(offCenter) dB")
    }

    /// Маска 1 — сигнал восстанавливается без потерь (окно и перекрытие складываются в 1), с задержкой в кадр.
    @Test func passesSignalWhenOpen() {
        let noise = SyntheticAudio.noise(amplitude: 0.2, duration: 1, sampleRate: Self.rate, seed: 9).samples
        var interleaved = [Float](repeating: 0, count: noise.count * 4)
        for frame in noise.indices {
            for channel in 0 ..< 4 {
                interleaved[frame * 4 + channel] = noise[frame]
            }
        }
        let post = SpatialPostFilter(geometry: geometry, sampleRate: Self.rate)
        post.spread = 1000
        var out: [Float] = []
        for start in stride(from: 0, to: noise.count - 160, by: 160) {
            out += post.process(AudioChunk(samples: Array(interleaved[start * 4 ..< (start + 160) * 4]), channelCount: 4,
                                           sampleRate: Self.rate), beam: Array(noise[start ..< start + 160]))
        }
        let delay = SpatialPostFilter.frameSize
        let difference = zip(out[4000 ..< 12000], noise[(4000 - delay) ..< (12000 - delay)]).map { $0 - $1 }
        let error = AudioLevelMeter.measure(difference).rmsDB - AudioLevelMeter.measure(Array(noise[4000 ..< 12000])).rmsDB
        // Ошибка — только от приглушённых постоянной составляющей и частоты Найквиста.
        #expect(error < -30, "ошибка \(error) dB к сигналу")
    }

    /// Конвейер: на узком луче шум сбоку тише шума спереди на 10+ dB; на широком постфильтра нет.
    @Test func pipelineNarrowBeam() {
        func level(from degrees: Double, width: Double) -> Float {
            var settings = AudioProcessingSettings.off
            settings.beamMode = .straight
            settings.beamWidth = width
            let pipeline = AudioPipeline(settings: settings)
            var levels = AudioLevels.silence
            let noise = SyntheticAudio.noise(amplitude: 0.2, duration: 1.5, sampleRate: Self.rate, seed: 6).samples
            let samples = array(noise, from: degrees)
            for start in stride(from: 0, to: noise.count - 160, by: 160) {
                levels = pipeline.processLevels(AudioChunk(samples: Array(samples[start * 4 ..< (start + 160) * 4]),
                                                           channelCount: 4, sampleRate: Self.rate))
            }
            return levels.output.envelopeDB
        }
        let narrow = level(from: 0, width: 0) - level(from: 60, width: 0)
        let wide = level(from: 0, width: 1) - level(from: 60, width: 1)
        #expect(narrow >= 10, "узкий: \(narrow) dB")
        #expect(narrow > wide + 4, "узкий \(narrow) dB, широкий \(wide) dB")
    }
}
