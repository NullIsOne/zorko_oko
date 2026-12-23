import AVFAudio
import CoreMedia
import Foundation
import NaturalLanguage
import Speech
import Testing
import ZvonkoSpeech

/// Разведка распознавания речи (этап 0.6, шаг 1): какие API Apple распознают русский и английский без сети,
/// с какой задержкой и сколько это стоит процессору. Сравниваются `SpeechTranscriber` и `DictationTranscriber`
/// (`SpeechAnalyzer`, macOS 26) и `SFSpeechRecognizer` с `requiresOnDeviceRecognition`.
///
/// Это замер, а не проверка: тест ничего не утверждает про время, только печатает отчёт в
/// `/tmp/zorko-speech-probe.txt`. Звук подаётся в темпе реального времени (кусками по 50 мс), иначе задержку
/// промежуточного текста не измерить. Запускается только по запросу:
/// `TEST_RUNNER_ZORKO_SPEECH_PROBE=1` — только синтетический шум (доступность и CPU без речи);
/// `TEST_RUNNER_ZORKO_SPEECH_PROBE=/путь/a.wav:/путь/b.wav` — ещё и записи владельца (они вне репозитория).
/// Модели языков не скачиваются: если модели нет, отчёт так и пишет. С `TEST_RUNNER_ZORKO_SPEECH_DOWNLOAD=1`
/// сначала качаются модели диктовки ru_RU и en_US тем же `DictationModels`, что и в приложении (скачивается только
/// модель, звук никуда не уходит), — тогда `DictationTranscriber` меряется на одном и двух распознавателях.
@Suite(.serialized, .timeLimit(.minutes(20))) struct SpeechProbeTests {
    static let probe = ProcessInfo.processInfo.environment["ZORKO_SPEECH_PROBE"]
    static let recordings: [URL] = (probe ?? "").split(separator: ":").map(String.init)
        .filter { $0 != "1" }.map { URL(fileURLWithPath: $0) }
    static let download = ProcessInfo.processInfo.environment["ZORKO_SPEECH_DOWNLOAD"] == "1"

    @Test(.enabled(if: SpeechProbeTests.probe != nil, "разведка по запросу: TEST_RUNNER_ZORKO_SPEECH_PROBE"))
    func probeRecognizers() async throws {
        var report = ProbeReport()
        report.line("Разведка распознавания, \(ProcessInfo.processInfo.operatingSystemVersionString)")
        guard #available(macOS 26, *) else {
            report.line("SpeechAnalyzer недоступен: macOS ниже 26")
            try report.save()
            return
        }
        if Self.download {
            report.line(await ProbeDownload.run())
        }
        let availability = await ProbeAvailability.collect()
        report.line(availability.text)

        var sources = [ProbeSource.synthetic()]
        for url in Self.recordings {
            sources.append(try await onOwnThread("чтение \(url.lastPathComponent)") { try ProbeSource.load(url) })
        }
        for config in availability.runnableConfigs {
            for source in sources {
                do {
                    report.line(try await ProbeRun.run(config, source: source).text)
                } catch {
                    report.line("\n== \(config.title) — \(source.name): не запустился, \(error)")
                }
            }
        }
        try report.save()
    }
}

// MARK: - Отчёт

struct ProbeReport {
    private(set) var text = ""

    mutating func line(_ value: String) {
        print(value)
        text += value + "\n"
    }

    func save() throws {
        try text.write(toFile: "/tmp/zorko-speech-probe.txt", atomically: true, encoding: .utf8)
    }
}

// MARK: - Загрузка моделей

@available(macOS 26, *)
enum ProbeDownload {
    /// Качает модели ru_RU и en_US через `DictationModels`: сколько ждали и чем кончилось.
    static func run() async -> String {
        var lines = ["Загрузка моделей DictationTranscriber (ru_RU, en_US), "
            + "резервов языков можно \(AssetInventory.maximumReservedLocales)"]
        let models = DictationModels()
        let start = DispatchTime.now()
        do {
            let missing = try await models.missing([.russian, .english])
            lines.append("  не хватало: \(missing.map(\.rawValue).joined(separator: ", "))")
            if !missing.isEmpty {
                var marks: [Int] = []
                for try await fraction in models.download(missing) {
                    let mark = Int(fraction * 4)
                    if !marks.contains(mark) {
                        marks.append(mark)
                        lines.append(String(format: "  %3.0f%% за %.1f с", fraction * 100, seconds(since: start)))
                    }
                }
            }
            let left = try await models.missing([.russian, .english])
            lines.append(String(format: "  готово за %.1f с, не хватает: ", seconds(since: start))
                + (left.isEmpty ? "ничего" : left.map(\.rawValue).joined(separator: ", ")))
        } catch {
            lines.append(String(format: "  не скачалось за %.1f с: ", seconds(since: start))
                + "\(SpeechModels.reason(error)) (\(error))")
        }
        return lines.joined(separator: "\n")
    }

    static func seconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }
}

// MARK: - Доступность

/// Какой распознаватель.
enum ProbeAPI: String, CaseIterable, Sendable {
    case speechTranscriber = "SpeechTranscriber"
    case dictationTranscriber = "DictationTranscriber"
    case sfSpeechRecognizer = "SFSpeechRecognizer (на устройстве)"
}

/// Набор распознавателей, которые слушают один и тот же звук.
struct ProbeConfig: Sendable {
    let api: ProbeAPI
    let locales: [Locale]

    var title: String {
        "\(api.rawValue) [\(locales.map(\.identifier).joined(separator: " + "))]"
    }
}

@available(macOS 26, *)
struct ProbeAvailability {
    static let russian = Locale(identifier: "ru_RU")
    static let english = Locale(identifier: "en_US")

    private(set) var text = ""
    private(set) var runnableConfigs: [ProbeConfig] = []

    static func collect() async -> ProbeAvailability {
        var result = ProbeAvailability()
        let infoKey = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
        result.add("Процесс: \(ProcessInfo.processInfo.processName), NSSpeechRecognitionUsageDescription: \(infoKey)")
        result.add("SFSpeechRecognizer.authorizationStatus: \(SFSpeechRecognizer.authorizationStatus().probeName)")

        result.add("SpeechTranscriber.isAvailable: \(SpeechTranscriber.isAvailable)")
        await result.addAnalyzer(
            api: .speechTranscriber,
            supported: await SpeechTranscriber.supportedLocales,
            installed: await SpeechTranscriber.installedLocales
        ) { locale in ProbeModules.speech(locale) }
        await result.addAnalyzer(
            api: .dictationTranscriber,
            supported: await DictationTranscriber.supportedLocales,
            installed: await DictationTranscriber.installedLocales
        ) { locale in ProbeModules.dictation(locale) }
        result.addRecognizer()
        return result
    }
}

@available(macOS 26, *)
enum ProbeModules {
    static func speech(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    static func dictation(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization],
                             attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }
}

// MARK: - Звук

/// Звук для распознавания: 16 кГц, моно, Float32.
struct ProbeSource: Sendable {
    static let sampleRate = 16000.0

    let name: String
    let samples: [Float]

    var duration: Double { Double(samples.count) / Self.sampleRate }

    /// 10 с тихого шума и 3 с тишины: распознавать нечего, видна цена работы вхолостую.
    static func synthetic() -> ProbeSource {
        var state: UInt64 = 0x5EED
        let noise = (0 ..< Int(10 * sampleRate)).map { _ -> Float in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * 0.01
        }
        return ProbeSource(name: "синтетика: шум −46 дБ", samples: noise + [Float](repeating: 0, count: Int(3 * sampleRate)))
    }

    /// WAV любой частоты и каналов → 16 кГц моно. Синхронный AVFoundation — только на своём потоке.
    static func load(_ url: URL) throws -> ProbeSource {
        let file = try AVAudioFile(forReading: url)
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                           frameCapacity: AVAudioFrameCount(file.length)) else {
            throw ProbeError.audio("буфер \(url.lastPathComponent)")
        }
        try file.read(into: input)
        let output = try ProbeConvert.buffer(input, to: ProbeConvert.mono16k)
        let samples = Array(UnsafeBufferPointer(start: output.floatChannelData?[0], count: Int(output.frameLength)))
        // Хвост тишины: финальный результат успевает прийти до конца подачи.
        return ProbeSource(name: url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent,
                           samples: samples + [Float](repeating: 0, count: Int(2 * sampleRate)))
    }
}

enum ProbeError: Error {
    case audio(String)
    case timeout(String)
}

enum ProbeConvert {
    static let mono16k: AVAudioFormat = {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: ProbeSource.sampleRate,
                                         channels: 1, interleaved: false) else {
            preconditionFailure("16 кГц моно Float32 — стандартный формат")
        }
        return format
    }()

    static func buffer(_ samples: ArraySlice<Float>) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: mono16k, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { pointer in
            if let base = pointer.baseAddress {
                buffer.floatChannelData?[0].update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    static func buffer(_ input: AVAudioPCMBuffer, to format: AVAudioFormat,
                       converter existing: AVAudioConverter? = nil) throws -> AVAudioPCMBuffer {
        if input.format == format {
            return input
        }
        guard let converter = existing ?? AVAudioConverter(from: input.format, to: format) else {
            throw ProbeError.audio("нет конвертера \(input.format) → \(format)")
        }
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw ProbeError.audio("буфер \(format)")
        }
        let feed = ConverterFeed(input)
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            feed.next(status)
        }
        if let error {
            throw error
        }
        return output
    }
}

// MARK: - Прогон

/// Что распознаватель выдал и когда: время — от начала подачи звука (звук подаётся в реальном темпе,
/// поэтому секунда звука и секунда часов совпадают).
struct ProbeEvent: Sendable {
    let wall: Double
    let isFinal: Bool
    /// Текст всего, что распознано с начала: финальные фразы + текущий промежуточный вариант.
    let words: [String]
    /// Слова финального результата с концом по звуку, с.
    let finalWords: [(text: String, end: Double)]
    let confidence: Double?
}

final class ProbeLog: @unchecked Sendable {
    private let lock = NSLock()
    private let start: DispatchTime
    private var events: [ProbeEvent] = []
    private var lockedError: String?

    init(start: DispatchTime) {
        self.start = start
    }

    var now: Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }

    var all: [ProbeEvent] { lock.withLock { events } }
    var error: String? { lock.withLock { lockedError } }

    func append(isFinal: Bool, words: [String], finalWords: [(text: String, end: Double)], confidence: Double?) {
        let event = ProbeEvent(wall: now, isFinal: isFinal, words: words, finalWords: finalWords, confidence: confidence)
        lock.withLock { events.append(event) }
    }

    func fail(_ message: String) {
        lock.withLock { lockedError = lockedError ?? message }
    }
}

/// Один распознаватель одного языка.
protocol ProbeEngine: AnyObject, Sendable {
    var locale: Locale { get }
    var log: ProbeLog { get }
    /// Кусок звука 16 кГц моно; зовётся с потока подачи.
    func feed(_ buffer: AVAudioPCMBuffer)
    func finish() async
}

enum ProbeRun {
    static let chunk = 0.05

    @available(macOS 26, *)
    static func run(_ config: ProbeConfig, source: ProbeSource) async throws -> ProbeRunReport {
        let cpuBefore = try await onOwnThread("ps") { CPUSnapshot.take() }
        let start = DispatchTime.now()
        var engines: [any ProbeEngine] = []
        for locale in config.locales {
            let log = ProbeLog(start: start)
            switch config.api {
            case .speechTranscriber:
                engines.append(try await AnalyzerEngine(locale: locale, log: log, module: ProbeModules.speech(locale)))
            case .dictationTranscriber:
                engines.append(try await AnalyzerEngine(locale: locale, log: log, module: ProbeModules.dictation(locale)))
            case .sfSpeechRecognizer:
                engines.append(try RecognizerEngine(locale: locale, log: log))
            }
        }
        let feedStart = DispatchTime.now()
        let pending = engines
        try await onOwnThread("подача звука", timeout: source.duration + 30) {
            let step = Int(chunk * ProbeSource.sampleRate)
            var offset = 0
            while offset < source.samples.count {
                let slice = source.samples[offset ..< min(offset + step, source.samples.count)]
                if let buffer = ProbeConvert.buffer(slice) {
                    pending.forEach { $0.feed(buffer) }
                }
                offset += step
                let due = feedStart.uptimeNanoseconds + UInt64(Double(offset) / ProbeSource.sampleRate * 1e9)
                let wait = Double(Int64(due) - Int64(DispatchTime.now().uptimeNanoseconds)) / 1e9
                if wait > 0 {
                    Thread.sleep(forTimeInterval: wait)
                }
            }
        }
        for engine in engines {
            await engine.finish()
        }
        let wall = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
        let cpuAfter = try await onOwnThread("ps") { CPUSnapshot.take() }
        let feedOffset = Double(feedStart.uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
        return ProbeRunReport(config: config, source: source, engines: engines, feedOffset: feedOffset,
                              cpu: CPUSnapshot.delta(from: cpuBefore, to: cpuAfter), wall: wall)
    }
}

// MARK: - SpeechAnalyzer

@available(macOS 26, *)
final class AnalyzerEngine: ProbeEngine, @unchecked Sendable {
    let locale: Locale
    let log: ProbeLog
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let converter: AVAudioConverter?
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var results: Task<Void, Never>?
    private var reserved = false

    init(locale: Locale, log: ProbeLog, module: some SpeechModule) async throws {
        self.locale = locale
        self.log = log
        format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) ?? ProbeConvert.mono16k
        converter = format == ProbeConvert.mono16k ? nil : AVAudioConverter(from: ProbeConvert.mono16k, to: format)
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input = continuation
        analyzer = SpeechAnalyzer(modules: [module])
        reserved = (try? await AssetInventory.reserve(locale: locale)) ?? false
        results = Task { [log] in
            await Self.collect(module, log: log)
        }
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        do {
            input.yield(AnalyzerInput(buffer: try ProbeConvert.buffer(buffer, to: format, converter: converter)))
        } catch {
            log.fail("конвертация: \(error)")
        }
    }

    func finish() async {
        input.finish()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            log.fail("завершение: \(error)")
        }
        await results?.value
        if reserved {
            await AssetInventory.release(reservedLocale: locale)
        }
    }
}

// MARK: - SFSpeechRecognizer

final class RecognizerEngine: ProbeEngine, @unchecked Sendable {
    let locale: Locale
    let log: ProbeLog
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let recognizer: SFSpeechRecognizer
    private var task: SFSpeechRecognitionTask?
    private let done = DispatchSemaphore(value: 0)

    init(locale: Locale, log: ProbeLog) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw ProbeError.audio("нет SFSpeechRecognizer \(locale.identifier)")
        }
        self.locale = locale
        self.log = log
        self.recognizer = recognizer
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        task = recognizer.recognitionTask(with: request) { [log, done] result, error in
            if let result {
                let segments = result.bestTranscription.segments
                let words = ProbeText.words(result.bestTranscription.formattedString)
                let timed = result.isFinal ? segments.map { ($0.substring, $0.timestamp + $0.duration) } : []
                let confidence = result.isFinal && !segments.isEmpty
                    ? segments.map { Double($0.confidence) }.reduce(0, +) / Double(segments.count) : nil
                log.append(isFinal: result.isFinal, words: words, finalWords: timed, confidence: confidence)
            }
            if let error {
                log.fail("SFSpeechRecognizer: \(error.localizedDescription)")
            }
            if error != nil || result?.isFinal == true {
                done.signal()
            }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }

    func finish() async {
        request.endAudio()
        let finished = (try? await onOwnThread("ожидание финала", timeout: 20) { [done] in
            done.wait(timeout: .now() + 15) == .success
        }) ?? false
        if !finished {
            log.fail("нет финального результата за 15 с после конца звука")
            task?.cancel()
        }
    }
}

// MARK: - Итоги прогона

struct ProbeRunReport {
    let config: ProbeConfig
    let source: ProbeSource
    let engines: [any ProbeEngine]
    let feedOffset: Double
    let cpu: CPUDelta
    let wall: Double

    var text: String {
        var lines = ["", "== \(config.title) — \(source.name), \(String(format: "%.1f", source.duration)) с"]
        lines.append(String(format: "Запуск до подачи звука: %.2f с; весь прогон %.1f с", feedOffset, wall))
        lines.append(cpu.text(wall: wall))
        for engine in engines {
            lines += engineLines(engine)
        }
        if engines.count == 2 {
            lines.append("Выбор языка по уверенности: \(languageChoice)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Задержка «конец слова по звуку → слово в тексте»: слово № i считается показанным, когда в тексте впервые
/// стало больше i слов (промежуточный вариант тоже считается); конец слова — по финальному результату.
struct ProbeLatency {
    let perWord: [Double]
    let firstText: Double?
    let firstWordEnd: Double?

    init(events: [ProbeEvent]) {
        var shown: [Double] = []
        for event in events where event.words.count > shown.count {
            shown += Array(repeating: event.wall, count: event.words.count - shown.count)
        }
        let finals = events.filter(\.isFinal).flatMap(\.finalWords).map(\.end)
        perWord = zip(shown, finals).compactMap { shownAt, end in end.isFinite ? shownAt - end : nil }
        firstText = shown.first
        firstWordEnd = finals.first { $0.isFinite }
    }

    var text: String {
        guard !perWord.isEmpty else {
            return "   задержка: нет слов с временем" + (firstText.map { String(format: " (первый текст на %.2f с)", $0) } ?? "")
        }
        let sorted = perWord.sorted()
        let median = sorted[sorted.count / 2]
        let p90 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]
        return String(format: "   задержка слова: медиана %.2f с, p90 %.2f с, слов %d; первый текст %.2f с, конец 1-го слова %.2f с",
                      median, p90, perWord.count, firstText ?? .nan, firstWordEnd ?? .nan)
    }
}

enum ProbeText {
    static func words(_ text: String) -> [String] {
        text.split { $0.isWhitespace }.map(String.init)
    }
}

// MARK: - CPU

/// Процессорное время всех процессов по `ps`: распознавание на устройстве часто идёт в системных службах,
/// а не в процессе теста, поэтому считаем разницу по всем процессам и показываем, кто вырос.
struct CPUSnapshot: Sendable {
    let seconds: [Int32: (name: String, cpu: Double)]

    static func take() -> CPUSnapshot {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,time=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var seconds: [Int32: (name: String, cpu: Double)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]) else {
                continue
            }
            let cpu = parts[1].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            seconds[pid] = (URL(fileURLWithPath: String(parts[2])).lastPathComponent, cpu)
        }
        return CPUSnapshot(seconds: seconds)
    }

    static func delta(from before: CPUSnapshot, to after: CPUSnapshot) -> CPUDelta {
        let own = ProcessInfo.processInfo.processIdentifier
        var grown: [(name: String, cpu: Double, own: Bool)] = []
        for (pid, entry) in after.seconds {
            let growth = entry.cpu - (before.seconds[pid]?.cpu ?? 0)
            if growth > 0.05 {
                grown.append((entry.name, growth, pid == own))
            }
        }
        return CPUDelta(processes: grown.sorted { $0.cpu > $1.cpu })
    }
}

struct CPUDelta {
    let processes: [(name: String, cpu: Double, own: Bool)]

    func text(wall: Double) -> String {
        let speech = processes.filter { $0.own || CPUDelta.isSpeech($0.name) }
        let total = speech.map(\.cpu).reduce(0, +)
        let parts = speech.map { String(format: "%@%@ %.0f %%", $0.name, $0.own ? " (тест)" : "", $0.cpu / wall * 100) }
        let top = processes.prefix(6).map { String(format: "%@ %.0f %%", $0.name, $0.cpu / wall * 100) }
        return String(format: "CPU речи: %.0f %% ядра (%@); больше всех выросли: %@",
                      total / wall * 100, parts.joined(separator: ", "), top.joined(separator: ", "))
    }

    static func isSpeech(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["speech", "dictation", "asr", "siri", "corespeech", "analyz"].contains { lower.contains($0) }
    }
}

// MARK: - Свой поток

/// Блокирующая работа (синхронный AVFoundation, ожидание семафора, подача звука со `sleep`) — на своём потоке,
/// вне общего пула Swift Concurrency, с ограничением по времени.
func onOwnThread<T: Sendable>(_ what: String, timeout: TimeInterval = 30,
                              _ body: @escaping @Sendable () throws -> T) async throws -> T {
    let once = ProbeOnce()
    return try await withCheckedThrowingContinuation { continuation in
        Thread.detachNewThread {
            let result = Result { try body() }
            if once.claim() {
                continuation.resume(with: result)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if once.claim() {
                continuation.resume(throwing: ProbeError.timeout(what))
            }
        }
    }
}

// MARK: - Названия

extension SFSpeechRecognizerAuthorizationStatus {
    var probeName: String {
        switch self {
        case .notDetermined: "не запрашивалось"
        case .denied: "отказано"
        case .restricted: "ограничено"
        case .authorized: "разрешено"
        @unknown default: "неизвестно (\(rawValue))"
        }
    }
}

@available(macOS 26, *)
extension AssetInventory.Status {
    var probeName: String {
        switch self {
        case .unsupported: "не поддерживается"
        case .supported: "поддерживается, не скачана"
        case .downloading: "скачивается"
        case .installed: "установлена"
        @unknown default: "неизвестно"
        }
    }
}

// MARK: - Private

@available(macOS 26, *)
private extension ProbeAvailability {
    mutating func add(_ value: String) {
        text += value + "\n"
    }

    mutating func addAnalyzer(api: ProbeAPI, supported: [Locale], installed: [Locale],
                              module: (Locale) -> any SpeechModule) async {
        func ruEn(_ locales: [Locale]) -> String {
            locales.map(\.identifier).filter { $0.hasPrefix("ru") || $0.hasPrefix("en") }.sorted()
                .joined(separator: ", ")
        }
        add("\(api.rawValue): поддержаны ru/en — \(ruEn(supported)); установлены ru/en — \(ruEn(installed))")
        var ready: [Locale] = []
        for locale in [Self.russian, Self.english] {
            let status = await AssetInventory.status(forModules: [module(locale)])
            add("  \(locale.identifier): модель \(status.probeName)")
            if status == .installed {
                ready.append(locale)
            }
        }
        for locale in ready {
            runnableConfigs.append(ProbeConfig(api: api, locales: [locale]))
        }
        if ready.count == 2 {
            runnableConfigs.append(ProbeConfig(api: api, locales: ready))
        }
    }

    mutating func addRecognizer() {
        let authorized = SFSpeechRecognizer.authorizationStatus() == .authorized
        var ready: [Locale] = []
        for locale in [Self.russian, Self.english] {
            let recognizer = SFSpeechRecognizer(locale: locale)
            let available = recognizer?.isAvailable ?? false
            let onDevice = recognizer?.supportsOnDeviceRecognition ?? false
            add("SFSpeechRecognizer \(locale.identifier): есть \(recognizer != nil), доступен \(available), "
                + "на устройстве \(onDevice)")
            if authorized && available && onDevice {
                ready.append(locale)
            }
        }
        if !authorized {
            add("  SFSpeechRecognizer не запускается: нет разрешения «Распознавание речи» (запрос без "
                + "NSSpeechRecognitionUsageDescription закрыл бы процесс)")
        }
        for locale in ready {
            runnableConfigs.append(ProbeConfig(api: .sfSpeechRecognizer, locales: [locale]))
        }
        if ready.count == 2 {
            runnableConfigs.append(ProbeConfig(api: .sfSpeechRecognizer, locales: ready))
        }
    }
}

/// Отдаёт конвертеру входной буфер один раз; дальше «пока нет данных», чтобы конвертер держал хвост
/// ресемплера до следующего куска.
private final class ConverterFeed: @unchecked Sendable {
    private var input: AVAudioPCMBuffer?

    init(_ input: AVAudioPCMBuffer) {
        self.input = input
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer = input else {
            status.pointee = .noDataNow
            return nil
        }
        input = nil
        status.pointee = .haveData
        return buffer
    }
}

@available(macOS 26, *)
private extension AnalyzerEngine {
    static func collect(_ module: some SpeechModule, log: ProbeLog) async {
        var finalized: [String] = []
        do {
            for try await result in module.results {
                guard let text = (result as? SpeechTranscriber.Result)?.text
                    ?? (result as? DictationTranscriber.Result)?.text else {
                    continue
                }
                let words = ProbeText.words(String(text.characters))
                if result.isFinal {
                    finalized += words
                    log.append(isFinal: true, words: finalized, finalWords: timedWords(text),
                               confidence: confidence(text))
                } else {
                    log.append(isFinal: false, words: finalized + words, finalWords: [], confidence: nil)
                }
            }
        } catch {
            log.fail("результаты: \(error)")
        }
    }

    static func timedWords(_ text: AttributedString) -> [(text: String, end: Double)] {
        text.runs.flatMap { run -> [(text: String, end: Double)] in
            let end = run.audioTimeRange.map { CMTimeGetSeconds(CMTimeRangeGetEnd($0)) } ?? .nan
            return ProbeText.words(String(text[run.range].characters)).map { ($0, end) }
        }
    }

    static func confidence(_ text: AttributedString) -> Double? {
        let values = text.runs.compactMap { $0.transcriptionConfidence }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

private extension ProbeRunReport {
    func engineLines(_ engine: any ProbeEngine) -> [String] {
        let events = engine.log.all.map { event in
            ProbeEvent(wall: event.wall - feedOffset, isFinal: event.isFinal, words: event.words,
                       finalWords: event.finalWords, confidence: event.confidence)
        }
        var lines = ["-- \(engine.locale.identifier): событий \(events.count), финальных \(events.filter(\.isFinal).count)"]
        if let error = engine.log.error {
            lines.append("   ошибка: \(error)")
        }
        let latency = ProbeLatency(events: events)
        lines.append(latency.text)
        let confidences = events.compactMap(\.confidence)
        if !confidences.isEmpty {
            lines.append(String(format: "   уверенность финальных: %.2f", confidences.reduce(0, +) / Double(confidences.count)))
        }
        let text = events.last?.words.joined(separator: " ") ?? ""
        lines.append("   текст: \(text)")
        if !text.isEmpty {
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = [.russian, .english]
            recognizer.processString(text)
            let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
                .map { "\($0.key.rawValue) \(String(format: "%.2f", $0.value))" }.sorted().joined(separator: ", ")
            lines.append("   NLLanguageRecognizer: \(hypotheses)")
        }
        return lines
    }

    var languageChoice: String {
        let scored = engines.map { engine -> (String, Double) in
            let values = engine.log.all.compactMap(\.confidence)
            return (engine.locale.identifier, values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count))
        }
        return scored.max { $0.1 < $1.1 }.map { "\($0.0)" } ?? "—"
    }
}

private final class ProbeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
