import Accelerate
import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Края слов через цепочку Kinect с настройками владельца (луч прямо, узкий, автоусиление): начало слова
/// в первых 50 мс теряет в среднем не больше 2 dB, конец в последних 150 мс — не больше 3 dB относительно сырого луча
/// (оба — относительно середины слова, за вычетом шума пауз). Синтетика: слова с резким и шипящим началом
/// и мягким затуханием спереди, диффузные отражения и шум микрофонов — у каждого свои.
@Suite struct WordEdgeTests {
    static let rate = 16000.0

    /// Слово: шипящее начало (80 мс полосового шума) или резкое, гласная 300 мс (гармоники 140 Гц), затухание
    /// с τ = 50 мс (до −30 dB — 170 мс).
    static func word(sibilant: Bool, random: inout SeededRandom) -> [Float] {
        var samples: [Float] = []
        if sibilant {
            var previous: Float = 0
            samples += (0 ..< Int(0.08 * rate)).map { index in
                let white = random.next() * 2 - 1
                defer { previous = white }
                let fade = min(Float(index) / Float(0.01 * rate), 1)
                return (white - previous) * 0.25 * fade
            }
        }
        let vowel = Int(0.3 * rate), decay = Int(0.17 * rate)
        samples += (0 ..< vowel + decay).map { index in
            let time = Double(index) / rate
            let envelope = index < vowel ? min(time / 0.005, 1) : exp(-(time - 0.3) / 0.05)
            let tone = (1 ... 25).reduce(0.0) { $0 + sin(2 * .pi * 140 * Double($1) * time) / Double($1) }
            return Float(envelope * tone * 0.3)
        }
        return samples
    }

    /// Сигнал моно: паузы и слова по очереди; диапазоны слов в мс.
    static func speech(random: inout SeededRandom) -> ([Float], [Range<Int>]) {
        var samples = [Float](repeating: 0, count: Int(0.5 * rate))
        var words: [Range<Int>] = []
        for index in 0 ..< 6 {
            let word = word(sibilant: index % 2 == 1, random: &random)
            let start = samples.count * 1000 / Int(rate)
            samples += word
            words.append(start ..< start + word.count * 1000 / Int(rate))
            samples += [Float](repeating: 0, count: Int(0.6 * rate))
        }
        return (samples, words)
    }

    /// На каждый микрофон: прямой звук спереди, свой хвост отражений (RT60 0,4 с, примерно вровень с прямым)
    /// и свой шум; каналы чередуются.
    static func array(_ dry: [Float], random: inout SeededRandom) -> [Float] {
        let tail = Int(0.4 * rate), step = 8
        let channels = (0 ..< 4).map { _ -> [Float] in
            var wet = dry
            for delay in stride(from: 80, to: tail, by: step) {
                var gain = (random.next() * 2 - 1) * 0.09 * Float(step).squareRoot() * expf(-6.9 * Float(delay) / Float(tail))
                let count = dry.count - delay
                dry.withUnsafeBufferPointer { source in
                    wet.withUnsafeMutableBufferPointer { target in
                        if let from = source.baseAddress, let into = target.baseAddress {
                            vDSP_vsma(from, 1, &gain, into + delay, 1, into + delay, 1, vDSP_Length(count))
                        }
                    }
                }
            }
            return wet.map { $0 * 0.02 + (random.next() * 2 - 1) * 0.0004 }
        }
        var interleaved = [Float](repeating: 0, count: dry.count * 4)
        for frame in dry.indices {
            for channel in 0 ..< 4 {
                interleaved[frame * 4 + channel] = channels[channel][frame]
            }
        }
        return interleaved
    }

    /// Мощность по 1 мс.
    static func power(_ samples: [Float], rate: Double) -> [Double] {
        let step = Int(rate / 1000)
        return stride(from: 0, to: samples.count - step + 1, by: step).map { start in
            Double(samples[start ..< start + step].reduce(0) { $0 + $1 * $1 }) / Double(step)
        }
    }

    static func mean(_ power: [Double], _ range: Range<Int>) -> Double {
        let lower = max(range.lowerBound, 0), upper = min(range.upperBound, power.count)
        return lower < upper ? power[lower ..< upper].reduce(0, +) / Double(upper - lower) : 0
    }

    static func db(_ value: Double) -> Double {
        10 * log10(max(value, 1e-14))
    }

    /// Задержка выхода относительно луча, мс (0…80): лучшая корреляция огибающих в dB.
    static func delay(_ output: [Double], reference: [Double]) -> Int {
        let count = min(output.count, reference.count) - 80
        return (0 ... 80).max { lhs, rhs in
            let score = { (lag: Int) in (0 ..< count).reduce(0.0) { $0 + db(reference[$1]) * db(output[$1 + lag]) } }
            return score(lhs) < score(rhs)
        } ?? 0
    }

    struct Loss {
        var onset: Double
        var tail: Double
        /// Затухание за концом слова: кадры 10 мс в 200 мс после конца, где в луче звук громче шума на 3 dB;
        /// средняя разница с лучом (оба — относительно середины слова), без вычитания шума.
        var softTail: Double
    }

    /// Потери начала (первые 50 мс) и конца (последние 150 мс) по словам синтетики.
    static func losses(settings: AudioProcessingSettings) -> [Loss] {
        var random = SeededRandom(seed: 3)
        let (dry, words) = Self.speech(random: &random)
        // Первые два слова — на установление автоусиления.
        return losses(dry: dry, words: Array(words.dropFirst(2)), settings: settings, random: &random)
    }

    /// Потери по словам `words` (мс) сигнала `dry`, пропущенного через массив и цепочку.
    static func losses(dry: [Float], words: [Range<Int>], settings: AudioProcessingSettings,
                       random: inout SeededRandom) -> [Loss] {
        let input = array(dry, random: &random)
        let pipeline = AudioPipeline(settings: settings)
        final class Collector: @unchecked Sendable {
            var beam: [Float] = []
        }
        let collector = Collector()
        pipeline.stageTap = { stage, samples, _ in
            if stage == .beam {
                collector.beam += samples
            }
        }
        let sink = FakeAudioSink()
        pipeline.sink = sink
        for start in stride(from: 0, to: dry.count - 160, by: 160) {
            pipeline.processLevels(AudioChunk(samples: Array(input[start * 4 ..< (start + 160) * 4]), channelCount: 4,
                                              sampleRate: rate))
        }
        let output = sink.samples
        let beam = power(collector.beam, rate: rate)
        let out = power(output, rate: AudioSinkFormat.sampleRate)
        let shift = delay(out, reference: beam)
        // Шум — медиана мощности в паузах (вне слов с запасом 300 мс на хвосты), после установления.
        func noise(_ series: [Double], shift: Int) -> Double {
            let pauses = series.indices.filter { index in
                index > 1000 && !words.contains { ($0.lowerBound + shift - 50 ..< $0.upperBound + shift + 300).contains(index) }
            }.map { series[$0] }.sorted()
            return pauses.isEmpty ? 0 : pauses[pauses.count / 2]
        }
        let beamNoise = noise(beam, shift: 0), outNoise = noise(out, shift: shift)
        func level(_ series: [Double], _ range: Range<Int>, shift: Int, noise: Double) -> Double {
            max(mean(series, range.lowerBound + shift ..< range.upperBound + shift) - noise, 1e-14)
        }
        return words.map { word in
            func loss(_ range: Range<Int>) -> Double {
                let edge = db(level(out, range, shift: shift, noise: outNoise) / level(beam, range, shift: 0, noise: beamNoise))
                let body = db(level(out, word, shift: shift, noise: outNoise) / level(beam, word, shift: 0, noise: beamNoise))
                return edge - body
            }
            let outBody = db(mean(out, word.lowerBound + shift ..< word.upperBound + shift))
            let beamBody = db(mean(beam, word))
            let soft = stride(from: word.upperBound, to: word.upperBound + 200, by: 10).compactMap { frame -> Double? in
                let beamLevel = mean(beam, frame ..< frame + 10)
                guard db(beamLevel) > db(beamNoise) + 3 else {
                    return nil
                }
                return db(mean(out, frame + shift ..< frame + shift + 10)) - outBody - (db(beamLevel) - beamBody)
            }
            return Loss(onset: loss(word.lowerBound ..< word.lowerBound + 50),
                        tail: loss(word.upperBound - 150 ..< word.upperBound),
                        softTail: soft.isEmpty ? 0 : soft.reduce(0, +) / Double(soft.count))
        }
    }

    /// Настройки владельца: луч прямо, ширина 0,066, автоусиление; без эха (опоры нет).
    static func ownerSettings(noiseSuppression: Bool) -> AudioProcessingSettings {
        var settings = AudioProcessingSettings.off
        settings.beamMode = .straight
        settings.beamWidth = 0.066
        settings.autoGain = true
        settings.targetLevelDB = -17
        settings.noiseSuppression = noiseSuppression
        settings.suppressionStrength = 0.405
        return settings
    }

    /// Слова чистой речи: кадры 10 мс не тише пика на 20 dB (края — уже над шумом), промежутки до 150 мс
    /// склеиваются; в мс.
    static func words(_ clean: [Float]) -> [Range<Int>] {
        let levels = power(clean, rate: rate)
        let frames = stride(from: 0, to: levels.count - 9, by: 10).map { db(mean(levels, $0 ..< $0 + 10)) }
        let peak = frames.max() ?? 0
        var words: [Range<Int>] = []
        for (index, level) in frames.enumerated() where level > peak - 20 {
            if let last = words.last, index * 10 - last.upperBound <= 150 {
                words[words.count - 1] = last.lowerBound ..< index * 10 + 10
            } else {
                words.append(index * 10 ..< index * 10 + 10)
            }
        }
        return words.filter { $0.count >= 150 }
    }

    /// `onsets` — проверять и начала.
    static func check(_ losses: [Loss], onsets: Bool = true) {
        let text = losses.map { String(format: "%.1f/%.1f/%.1f", $0.onset, $0.tail, $0.softTail) }.joined(separator: " ")
        let onset = losses.map(\.onset).reduce(0, +) / Double(max(losses.count, 1))
        let softTail = losses.map(\.softTail).reduce(0, +) / Double(max(losses.count, 1))
        // Затухание за концом слова: до исправления хвостов −3,7 dB (сила 0,405) и −4,3 dB (1,0), после — −2,7.
        #expect(softTail >= -3.2, "затухание \(softTail) dB; начало/конец/затухание по словам, dB: \(text)")
        let tail = losses.map(\.tail).reduce(0, +) / Double(max(losses.count, 1))
        #expect(!losses.isEmpty)
        #expect(!onsets || onset >= -2, "начало/конец по словам, dB: \(text)")
        #expect(tail >= -3, "начало/конец по словам, dB: \(text)")
    }

    /// С шумоподавлением на силе владельца и на 1,0 — настоящая речь (синтез в память, без проигрывания):
    /// синтетические гласные RNNoise речью не считает. Проверяются концы: начала RNNoise режет, пока его VAD
    /// не поднялся (30–50 мс), — это лечит только упреждение (решение владельца).
    @Test(.enabled(if: AVSpeechSynthesisVoice(language: "ru-RU") != nil, "нужен русский голос синтеза речи"))
    @MainActor
    func suppressionKeepsEdgesOnSpeech() async throws {
        let text = "Хорошо, спасибо. Слушай, сейчас посмотрю. Фух, всё. Хорошо, спасибо. Слушай, сейчас посмотрю."
        let speech48 = try #require(await FarFieldSpeech.speech(text))
        let peak = speech48.map(abs).max() ?? 1
        let clean = [Float](repeating: 0, count: Int(0.5 * Self.rate))
            + FarFieldSpeech.resample(speech48, from: 48000, to: Self.rate).map { $0 / max(peak, 1e-6) * 0.5 }
        // Первые два слова — на установление автоусиления и шумоподавления.
        let words = Array(Self.words(clean).dropFirst(2))
        for strength in [0.405, 1.0] {
            var settings = Self.ownerSettings(noiseSuppression: true)
            settings.suppressionStrength = strength
            var random = SeededRandom(seed: 5)
            Self.check(Self.losses(dry: clean, words: words, settings: settings, random: &random), onsets: false)
        }
    }

    /// Без шумоподавления (постфильтр, шлюз, автоусиление): синтетика доходит до всех звеньев.
    @Test func narrowBeamKeepsEdges() {
        let losses = Self.losses(settings: Self.ownerSettings(noiseSuppression: false))
        let text = losses.map { String(format: "%.1f/%.1f", $0.onset, $0.tail) }.joined(separator: " ")
        let onset = losses.map(\.onset).reduce(0, +) / Double(losses.count)
        let tail = losses.map(\.tail).reduce(0, +) / Double(losses.count)
        // В среднем по словам — как в плане; каждое слово — с запасом на разброс синтетики.
        // До исправления хвостов: конец в среднем −4,3 dB, на шипящих словах −6,0 и −6,6.
        #expect(onset >= -2 && losses.allSatisfy { $0.onset >= -3 }, "начало/конец по словам, dB: \(text)")
        #expect(tail >= -3 && losses.allSatisfy { $0.tail >= -4 }, "начало/конец по словам, dB: \(text)")
    }
}

/// Детерминированный шум для тестов.
struct SeededRandom {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    /// 0…1.
    mutating func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Double(state >> 11) / Double(1 << 53))
    }
}
