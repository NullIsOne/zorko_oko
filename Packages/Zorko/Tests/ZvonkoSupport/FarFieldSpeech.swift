import Accelerate
import AVFoundation
import Foundation

/// Тихая речь издалека для тестов дальнего микрофона. Речь — синтез `AVSpeechSynthesizer` прямо в память
/// (`write`, без проигрывания и без файлов), дальше комната (отражения RT60 ~0,4 с), уровень речи и шум комнаты
/// (розовый шум и гул 50 Гц). Синтетические «гласные» RNNoise речью не считает, поэтому нужна настоящая речь.
public enum FarFieldSpeech {
    public static let rate = 48000.0

    /// Речь моно 48 кГц; nil — в системе нет голоса.
    @MainActor
    public static func speech(_ text: String, language: String = "ru-RU") async -> [Float]? {
        guard let voice = AVSpeechSynthesisVoice(language: language) else {
            return nil
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        let synthesizer = AVSpeechSynthesizer()
        let collected = await withCheckedContinuation { (continuation: CheckedContinuation<([Float], Double), Never>) in
            var samples: [Float] = []
            var sampleRate = 0.0
            var finished = false
            synthesizer.write(utterance) { buffer in
                guard !finished, let pcm = buffer as? AVAudioPCMBuffer else {
                    return
                }
                guard pcm.frameLength > 0 else {
                    finished = true
                    continuation.resume(returning: (samples, sampleRate))
                    return
                }
                sampleRate = pcm.format.sampleRate
                let count = Int(pcm.frameLength)
                if let data = pcm.floatChannelData {
                    samples += UnsafeBufferPointer(start: data[0], count: count)
                } else if let data = pcm.int16ChannelData {
                    samples += UnsafeBufferPointer(start: data[0], count: count).map { Float($0) / 32768 }
                }
            }
        }
        let (samples, sampleRate) = collected
        guard !samples.isEmpty, sampleRate > 0 else {
            return nil
        }
        return resample(samples, from: sampleRate, to: rate)
    }

    /// Речь как с дальнего микрофона: отражения, уровень активной речи `speechDB`, шум комнаты `noiseDB` (RMS).
    public static func farField(_ clean: [Float], speechDB: Float, noiseDB: Float, seed: UInt64 = 7) -> [Float] {
        var random = Random(seed: seed)
        let tail = Int(0.4 * rate)
        var wet = clean
        // Хвост отражений: шум с экспоненциальным спадом, отвод каждые 16 отсчётов (×16), сложение через vDSP —
        // в отладочной сборке поэлементная свёртка шла минуту.
        let step = 16
        for delay in stride(from: 120, to: tail, by: step) {
            var gain = random.next() * 0.06 * Float(step) * expf(-6.9 * Float(delay) / Float(tail))
            let count = clean.count - delay
            guard count > 0 else {
                continue
            }
            clean.withUnsafeBufferPointer { source in
                wet.withUnsafeMutableBufferPointer { target in
                    guard let from = source.baseAddress, let into = target.baseAddress else {
                        return
                    }
                    vDSP_vsma(from, 1, &gain, into + delay, 1, into + delay, 1, vDSP_Length(count))
                }
            }
        }
        let frames = speechFrames(clean)
        let active = frames.map { rmsPower(wet[$0 * frame ..< ($0 + 1) * frame]) }.reduce(0, +) / Float(max(frames.count, 1))
        let scale = powf(10, (speechDB - 10 * log10f(max(active, 1e-20))) / 20)
        var pink = PinkNoise()
        let noise = (0 ..< wet.count).map { _ in pink.next(&random) }
        let noiseScale = powf(10, (noiseDB - 10 * log10f(max(rmsPower(noise[...]), 1e-20))) / 20)
        let hum = powf(10, (noiseDB - 10) / 20) * 1.414
        return wet.indices.map { index in
            wet[index] * scale + noise[index] * noiseScale + hum * sinf(2 * .pi * 50 * Float(Double(index) / rate))
        }
    }

    /// Простой ресемплинг линейной интерполяцией (для подготовки тестового сигнала).
    public static func resample(_ samples: [Float], from source: Double, to target: Double) -> [Float] {
        let count = Int(Double(samples.count) * target / source)
        return (0 ..< count).map { index in
            let position = Double(index) * source / target
            let left = Int(position)
            let fraction = Float(position - Double(left))
            let right = min(left + 1, samples.count - 1)
            return samples[min(left, samples.count - 1)] * (1 - fraction) + samples[right] * fraction
        }
    }

    // MARK: - Оценка

    public static let frame = 480

    public struct Damage: Sendable, CustomStringConvertible {
        /// Доля кадров речи, ослабленных больше чем на 12 dB относительно той же речи без комнаты и шума.
        public var cutFraction: Double
        /// Обрывки: такие провалы длиной от 30 мс.
        public var gaps: Int
        /// Медиана уровня речи на выходе, dBFS.
        public var speechDB: Float
        /// Медиана уровня в паузах относительно речи, dB.
        public var pausesDB: Float

        public var description: String {
            String(format: "срезано %.1f%%, обрывков %d, речь %.1f dBFS, паузы %.1f dB", cutFraction * 100, gaps, speechDB,
                   pausesDB)
        }
    }

    /// Сравнить выход обработки с чистой речью кадр за кадром (уровни выровнены по медиане речи).
    public static func damage(clean: [Float], output: [Float], delay: Int? = nil) -> Damage {
        let delay = delay ?? bestDelay(clean: clean, output: output)
        let speech = speechFrames(clean)
        let count = clean.count / frame
        let cleanDB = (0 ..< count).map { 10 * log10f(max(rmsPower(clean[$0 * frame ..< ($0 + 1) * frame]), 1e-12)) }
        let peak = cleanDB.max() ?? 0
        let outDB = (0 ..< count).map { index -> Float in
            let start = max(0, min(index * frame + delay, output.count - frame))
            return 10 * log10f(max(rmsPower(output[start ..< start + frame]), 1e-12))
        }
        let outMedian = median(speech.map { outDB[$0] })
        let cleanMedian = median(speech.map { cleanDB[$0] })
        var cut = 0, gaps = 0, run = 0
        for index in speech {
            if (outDB[index] - outMedian) - (cleanDB[index] - cleanMedian) < -12 {
                cut += 1
                run += 1
            } else {
                gaps += run >= 3 ? 1 : 0
                run = 0
            }
        }
        let pauses = (0 ..< count).filter { cleanDB[$0] < peak - 60 }.map { outDB[$0] }
        return Damage(cutFraction: Double(cut) / Double(max(speech.count, 1)), gaps: gaps, speechDB: outMedian,
                      pausesDB: median(pauses) - outMedian)
    }

    /// Задержка обработки (0…100 мс, шаг 1 мс), при которой огибающие чистой речи и выхода совпадают лучше всего.
    static func bestDelay(clean: [Float], output: [Float]) -> Int {
        let count = min(clean.count, output.count) / frame
        func envelope(_ samples: [Float], from offset: Int) -> [Float] {
            (0 ..< count - 12).map { index in
                let start = min(index * frame + offset, samples.count - frame)
                return sqrtf(rmsPower(samples[start ..< start + frame]))
            }
        }
        let reference = envelope(clean, from: 0)
        var best = (delay: 0, score: -Float.infinity)
        for delay in stride(from: 0, through: 4800, by: 48) {
            let shifted = envelope(output, from: delay)
            let score = zip(reference, shifted).reduce(Float(0)) { $0 + $1.0 * $1.1 }
                / max(sqrtf(shifted.reduce(0) { $0 + $1 * $1 }), 1e-12)
            if score > best.score {
                best = (delay, score)
            }
        }
        return best.delay
    }

    /// Кадры (по 10 мс), где в чистой речи есть звук: не тише пика на 30 dB.
    static func speechFrames(_ clean: [Float]) -> [Int] {
        let count = clean.count / frame
        let levels = (0 ..< count).map { 10 * log10f(max(rmsPower(clean[$0 * frame ..< ($0 + 1) * frame]), 1e-12)) }
        let peak = levels.max() ?? 0
        return (0 ..< count).filter { levels[$0] > peak - 30 }
    }

    static func rmsPower(_ samples: ArraySlice<Float>) -> Float {
        samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))
    }

    static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        return sorted.isEmpty ? -120 : sorted[sorted.count / 2]
    }

    struct Random {
        var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Double(Int64(bitPattern: state >> 11)) / Double(1 << 53))
        }
    }

    struct PinkNoise {
        var b0: Float = 0
        var b1: Float = 0
        var b2: Float = 0

        mutating func next(_ random: inout Random) -> Float {
            let white = random.next()
            b0 = 0.997_65 * b0 + white * 0.099_046
            b1 = 0.963 * b1 + white * 0.296_516_4
            b2 = 0.57 * b2 + white * 1.052_691_3
            return b0 + b1 + b2 + white * 0.1848
        }
    }
}
