import Foundation
import Testing
import ZorkoCore
@testable import ZvonkoProcessing

/// Разбор краёв слов по звеньям на записях «Сохранить для разбора» (raw-input.wav, call.wav, trace.json).
/// Записи владельца в репозиторий не попадают: тест запускается, только если путь к ним задан
/// (`TEST_RUNNER_ZORKO_EDGE_RECORDINGS=/путь/1:/путь/2 xcodebuild … test`), и печатает таблицу потерь.
///
/// Цепочка та же, что в приложении, с настройками записи; вход прогоняется дважды, считается второй проход
/// (автоусиление и оценки шума уже установились, как в приложении к моменту записи). Для каждого слова
/// (по огибающей сырого луча) — потеря уровня в первых 50/100 мс и последних 150/300 мс после каждого звена
/// относительно сырого луча, за вычетом общего изменения уровня слова (усиление не считается потерей)
/// и шума паузы этого отвода.
@Suite struct EdgeAnalysisTests {
    static let recordings: [String] = (ProcessInfo.processInfo.environment["ZORKO_EDGE_RECORDINGS"] ?? "")
        .split(separator: ":").map(String.init)

    @Test(.enabled(if: !EdgeAnalysisTests.recordings.isEmpty, "нужен путь к записям разбора"))
    func edgesByStage() throws {
        var report = ""
        for path in Self.recordings {
            let recording = try EdgeRecording(folder: URL(fileURLWithPath: path))
            var variants = [("как записано", recording.settings)]
            var withSuppression = recording.settings
            if !withSuppression.noiseSuppression {
                withSuppression.noiseSuppression = true
                withSuppression.suppressionStrength = 0.405
                variants.append(("с шумоподавлением 0,405", withSuppression))
            }
            var pureSuppression = withSuppression
            pureSuppression.suppressionStrength = 1
            variants.append(("шумоподавление 1,0 (без подмеса исходного)", pureSuppression))
            var bare = recording.settings
            bare.beamWidth = 1
            variants.append(("широкий луч (без постфильтра и шлюза)", bare))
            for (name, settings) in variants {
                let taps = EdgeAnalysis.run(recording, settings: settings)
                report += EdgeAnalysis.report(title: "\(URL(fileURLWithPath: path).lastPathComponent) — \(name)",
                                              taps: taps, recorded: name == "как записано" ? recording.call : nil)
            }
        }
        print(report)
        try report.write(toFile: "/tmp/zorko-edges-report.txt", atomically: true, encoding: .utf8)
    }
}

/// Запись разбора.
struct EdgeRecording {
    let raw: [Float]
    let channels: Int
    let sampleRate: Double
    let call: [Float]
    let settings: AudioProcessingSettings

    init(folder: URL) throws {
        let raw = try WAVFile(url: folder.appendingPathComponent("raw-input.wav"))
        self.raw = raw.samples
        channels = raw.channels
        sampleRate = raw.sampleRate
        call = try WAVFile(url: folder.appendingPathComponent("call.wav")).samples
        struct Report: Decodable {
            let settings: AudioProcessingSettings
        }
        let data = try Data(contentsOf: folder.appendingPathComponent("trace.json"))
        settings = try JSONDecoder().decode(Report.self, from: data).settings
    }
}

/// WAV Float32 или Int16 (как пишет `DebugWAV`).
struct WAVFile {
    struct FormatError: Error {}

    let samples: [Float]
    let channels: Int
    let sampleRate: Double

    init(url: URL) throws {
        let bytes = [UInt8](try Data(contentsOf: url))
        func u32(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24 }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        var offset = 12
        var channels = 0, rate = 0, bits = 0, format = 0
        var samples: [Float]?
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset ..< offset + 4], as: UTF8.self)
            let size = u32(offset + 4)
            let body = offset + 8
            if id == "fmt " {
                format = u16(body)
                channels = u16(body + 2)
                rate = u32(body + 4)
                bits = u16(body + 14)
            } else if id == "data" {
                let end = min(body + size, bytes.count)
                if format == 3, bits == 32 {
                    samples = bytes[body ..< end].withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                } else if bits == 16 {
                    samples = bytes[body ..< end].withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
                }
            }
            offset = body + size + (size & 1)
        }
        guard let samples, channels > 0, rate > 0 else {
            throw FormatError()
        }
        self.samples = samples
        self.channels = channels
        self.sampleRate = Double(rate)
    }
}

/// Прогон цепочки с отводами и подсчёт потерь на краях.
enum EdgeAnalysis {
    /// Отвод: звук после звена и его частота.
    struct Tap {
        var samples: [Float] = []
        var rate: Double = 0
    }

    final class Collector: @unchecked Sendable {
        let lock = NSLock()
        var taps: [AudioStage: Tap] = [:]
        var recording = false

        func append(_ stage: AudioStage, _ samples: [Float], _ rate: Double) {
            lock.withLock {
                guard recording else {
                    return
                }
                taps[stage, default: Tap(rate: rate)].samples += samples
            }
        }
    }

    /// Кусок источника Kinect: 164 кадра при 16 кГц (≈10,25 мс, как в следе записи).
    static let chunkFrames = 164

    static func run(_ recording: EdgeRecording, settings: AudioProcessingSettings) -> [AudioStage: Tap] {
        let pipeline = AudioPipeline(settings: settings)
        let collector = Collector()
        pipeline.stageTap = { stage, samples, rate in collector.append(stage, samples, rate) }
        let frames = recording.raw.count / recording.channels
        for pass in 0 ..< 2 {
            collector.lock.withLock { collector.recording = pass == 1 }
            var start = 0
            while start < frames {
                let count = min(chunkFrames, frames - start)
                let slice = Array(recording.raw[start * recording.channels ..< (start + count) * recording.channels])
                pipeline.processLevels(AudioChunk(samples: slice, channelCount: recording.channels,
                                                  sampleRate: recording.sampleRate))
                start += count
            }
        }
        return collector.lock.withLock { collector.taps }
    }

    /// Мощность по кадрам 1 мс.
    static func power(_ samples: [Float], rate: Double) -> [Double] {
        let step = Int(rate / 1000)
        return stride(from: 0, to: samples.count - step + 1, by: step).map { start in
            var sum = 0.0
            for index in start ..< start + step {
                sum += Double(samples[index]) * Double(samples[index])
            }
            return sum / Double(step)
        }
    }

    static func db(_ power: Double) -> Double {
        10 * log10(max(power, 1e-14))
    }

    /// Задержка отвода относительно луча, мс: максимум корреляции огибающих в dB на 0…80 мс.
    static func latency(of tap: [Double], reference: [Double]) -> Int {
        let a = reference.map(db), b = tap.map(db)
        let count = min(a.count, b.count) - 80
        guard count > 100 else {
            return 0
        }
        let meanA = a.prefix(count).reduce(0, +) / Double(count)
        return (0 ... 80).max { lhs, rhs in
            score(a, b, lag: lhs, count: count, mean: meanA) < score(a, b, lag: rhs, count: count, mean: meanA)
        } ?? 0
    }

    static func score(_ a: [Double], _ b: [Double], lag: Int, count: Int, mean: Double) -> Double {
        let slice = b[lag ..< lag + count]
        let meanB = slice.reduce(0, +) / Double(count)
        var sum = 0.0
        for index in 0 ..< count {
            sum += (a[index] - mean) * (slice[slice.startIndex + index] - meanB)
        }
        return sum
    }

    /// Речь по VAD RNNoise на сыром луче (моно 48 кГц), по 10 мс: шум (сверло, телевизор)
    /// словом не считается. Кадры с VAD ≥ 0,5, промежутки до 150 мс склеиваются, короче 150 мс отбрасываются;
    /// края расширяются по огибающей луча, пока она громче шума паузы на 3 dB (до 150 мс в начале, до 300 мс в конце).
    static func words(input: [Float], beam: [Double]) -> [Range<Int>] {
        let vad = NoiseSuppressor()
        let frameSize = NoiseSuppressor.frameSize
        let voiced = stride(from: 0, to: input.count - frameSize + 1, by: frameSize).map { start -> Bool in
            _ = vad.process(Array(input[start ..< start + frameSize]))
            return vad.voiceProbability >= NoiseSuppressor.speechProbability
        }
        var segments: [Range<Int>] = []
        var index = 0
        while index < voiced.count {
            guard voiced[index] else {
                index += 1
                continue
            }
            var end = index + 1
            var cursor = index + 1
            while cursor < voiced.count, cursor - end < 15 {
                if voiced[cursor] {
                    end = cursor + 1
                }
                cursor += 1
            }
            if end - index >= 15 {
                segments.append(index * 10 ..< end * 10)
            }
            index = cursor
        }
        let outside = beam.indices.filter { frame in !segments.contains { $0.contains(frame) } }.map { beam[$0] }.sorted()
        let floor = db(outside.isEmpty ? 0 : outside[outside.count / 2])
        func loud(_ frame: Int) -> Bool {
            frame >= 0 && frame + 10 <= beam.count && db(mean(beam, frame ..< frame + 10)) > floor + 3
        }
        return segments.map { segment in
            var start = segment.lowerBound, stop = segment.upperBound
            while start > segment.lowerBound - 150, loud(start - 10) {
                start -= 10
            }
            while stop < segment.upperBound + 300, loud(stop) {
                stop += 10
            }
            return start ..< stop
        }
    }

    static func mean(_ power: [Double], _ range: Range<Int>) -> Double {
        let lower = max(range.lowerBound, 0), upper = min(range.upperBound, power.count)
        guard lower < upper else {
            return 0
        }
        let clipped = lower ..< upper
        return power[clipped].reduce(0, +) / Double(clipped.count)
    }

    /// Шум паузы: медиана мощности вне слов.
    static func pauseNoise(_ power: [Double], words: [Range<Int>], shift: Int) -> Double {
        var outside: [Double] = []
        for index in power.indices {
            let inWord = words.contains { ($0.lowerBound + shift - 30 ..< $0.upperBound + shift + 30).contains(index) }
            if !inWord {
                outside.append(power[index])
            }
        }
        let sorted = outside.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    struct Edges {
        var onset50 = 0.0, onset100 = 0.0, tail150 = 0.0, tail300 = 0.0
        /// Мягкие края: кадры 10 мс от −100 до +50 мс у начала и от −150 до +150 мс у конца, где в луче звук
        /// громче шума паузы на 3 dB; средняя разница с лучом (оба — относительно середины слова), без вычитания шума.
        var softOnset = 0.0, softTail = 0.0
    }

    /// Огибающая отвода, его задержка относительно луча (мс) и шум паузы.
    struct Series {
        let power: [Double]
        let shift: Int
        let noise: Double
    }

    /// Потери краёв слова в отводе относительно луча, dB (минус — край тише, чем середина слова).
    static func edges(tap: Series, beam: Series, word: Range<Int>) -> Edges {
        func speech(_ series: Series, _ range: Range<Int>) -> Double {
            max(mean(series.power, range.lowerBound + series.shift ..< range.upperBound + series.shift) - series.noise, 1e-14)
        }
        func loss(_ range: Range<Int>) -> Double {
            db(speech(tap, range) / speech(beam, range)) - db(speech(tap, word) / speech(beam, word))
        }
        func soft(_ range: Range<Int>) -> Double {
            let tapBody = db(mean(tap.power, word.lowerBound + tap.shift ..< word.upperBound + tap.shift))
            let beamBody = db(mean(beam.power, word))
            let differences = stride(from: range.lowerBound, to: range.upperBound, by: 10).compactMap { frame -> Double? in
                let beamLevel = mean(beam.power, frame ..< frame + 10)
                guard db(beamLevel) > db(beam.noise) + 3 else {
                    return nil
                }
                let tapLevel = mean(tap.power, frame + tap.shift ..< frame + tap.shift + 10)
                return (db(tapLevel) - tapBody) - (db(beamLevel) - beamBody)
            }
            return differences.isEmpty ? 0 : differences.reduce(0, +) / Double(differences.count)
        }
        let start = word.lowerBound, end = word.upperBound
        return Edges(onset50: loss(start ..< start + 50), onset100: loss(start ..< start + 100),
                     tail150: loss(end - 150 ..< end), tail300: loss(end - 300 ..< end),
                     softOnset: soft(start - 100 ..< start + 50), softTail: soft(end - 150 ..< end + 150))
    }

    /// Огибающие по 10 мс вокруг краёв (dB относительно середины слова в этом отводе, с учётом задержки):
    /// видно, где начинается звук и с какого кадра его пропускает каждое звено.
    static func profiles(series: [(String, [Double], Int)], words: [Range<Int>]) -> String {
        var text = ""
        for word in words {
            for (label, from, to) in [("начало", word.lowerBound - 150, word.lowerBound + 150),
                                      ("конец", word.upperBound - 200, word.upperBound + 300)] {
                text += "\(label) слова \(word.lowerBound)–\(word.upperBound), кадры 10 мс от \(from - word.lowerBound) мс:\n"
                for (name, tap, shift) in series {
                    let body = db(mean(tap, word.lowerBound + shift ..< word.upperBound + shift))
                    let values = stride(from: from, to: to, by: 10).map { start in
                        String(format: "%4.0f", db(mean(tap, start + shift ..< start + shift + 10)) - body)
                    }
                    text += name.padding(toLength: 16, withPad: " ", startingAt: 0) + values.joined() + "\n"
                }
            }
        }
        return text
    }

    static func report(title: String, taps: [AudioStage: Tap], recorded: [Float]?) -> String {
        guard let beamTap = taps[.beam] else {
            return "\n## \(title)\nнет луча (не Kinect?)\n"
        }
        let beam = power(beamTap.samples, rate: beamTap.rate)
        // VAD — по сырому лучу (48 кГц), чтобы разметка слов не зависела от правок звеньев.
        let beam48 = AudioResampler(inputRate: beamTap.rate).process(beamTap.samples)
        let wordRanges = words(input: beam48, beam: beam)
        let beamNoise = pauseNoise(beam, words: wordRanges, shift: 0)
        var text = "\n## \(title)\n"
        text += "слова (мс): " + wordRanges.map { "\($0.lowerBound)–\($0.upperBound)" }.joined(separator: ", ") + "\n"
        text += "звено            задержка  нач.50  нач.100  кон.150  кон.300  мягк.нач мягк.кон  пауза dBFS  (среднее по словам, dB)\n"
        var series: [(String, [Double])] = AudioStage.allCases.compactMap { stage in
            taps[stage].map { (stage.rawValue, power($0.samples, rate: $0.rate)) }
        }
        if let recorded {
            series.append(("call.wav", power(recorded, rate: AudioSinkFormat.sampleRate)))
        }
        var perWord: [String] = []
        let shifted = series.map { ($0.0, $0.1, latency(of: $0.1, reference: beam)) }
        for (name, tap, shift) in shifted {
            let noise = pauseNoise(tap, words: wordRanges, shift: shift)
            let series = Series(power: tap, shift: shift, noise: noise)
            let reference = Series(power: beam, shift: 0, noise: beamNoise)
            let all = wordRanges.map { edges(tap: series, beam: reference, word: $0) }
            func average(_ key: KeyPath<Edges, Double>) -> String {
                let value = all.isEmpty ? 0 : all.map { $0[keyPath: key] }.reduce(0, +) / Double(all.count)
                return String(format: "%7.1f", value)
            }
            let padded = name.padding(toLength: 16, withPad: " ", startingAt: 0)
            text += "\(padded) \(String(format: "%5d мс", shift)) \(average(\.onset50))  \(average(\.onset100))  "
                + "\(average(\.tail150))  \(average(\.tail300))  \(average(\.softOnset))  \(average(\.softTail))   "
                + "\(String(format: "%7.1f", db(noise)))\n"
            perWord.append("\(padded) " + all.map { String(format: "%5.1f/%5.1f", $0.onset50, $0.tail150) }.joined(separator: "  "))
        }
        text += "по словам (нач.50 / кон.150):\n" + perWord.joined(separator: "\n") + "\n"
        text += profiles(series: shifted, words: wordRanges)
        return text
    }
}
