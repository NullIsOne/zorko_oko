import Foundation

/// «Запись речи для разбора» (Debug): обработанный звук 16 кГц и всё, что выдал распознаватель, с временем.
/// Сохраняется в выбранную папку вне репозитория: speech-ГГГГММДД-ЧЧММСС/audio.wav и transcript.json.
/// По записи офлайн-тест считает WER и задержки (`SpeechReplay`).
public struct SpeechRecording: Codable, Sendable, Equatable {
    /// Одно обновление распознавателя.
    public struct Entry: Codable, Sendable, Equatable {
        /// Когда пришло, с от начала записи.
        public var time: TimeInterval
        /// Задержка «конец слова → текст», с; nil — не измерена.
        public var latency: TimeInterval?
        public var update: TranscriptUpdate

        public init(time: TimeInterval, latency: TimeInterval?, update: TranscriptUpdate) {
            self.time = time
            self.latency = latency
            self.update = update
        }
    }

    public var created: Date
    /// Язык из настройки («auto», «russian», «english»).
    public var languageSetting: String
    public var entries: [Entry]

    public init(created: Date, languageSetting: String, entries: [Entry] = []) {
        self.created = created
        self.languageSetting = languageSetting
        self.entries = entries
    }

    public static let audioFile = "audio.wav"
    public static let transcriptFile = "transcript.json"

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SpeechRecording {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SpeechRecording.self, from: data)
    }

    /// Финальные фразы по порядку.
    public var finals: [TranscriptUpdate] { entries.map(\.update).filter(\.isFinal) }
}

/// Пишет «Запись речи для разбора»: звук с очереди отвода, обновления с главного потока.
public final class SpeechRecorder: @unchecked Sendable {
    /// Дольше не пишем, с: 10 минут звука — около 19 МБ.
    public static let maxDuration: TimeInterval = 600

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private let start: TimeInterval
    // Под `lock`.
    private var samples: [Float] = []
    private var recording: SpeechRecording

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    public init(languageSetting: String, created: Date = Date(),
                clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        start = clock()
        recording = SpeechRecording(created: created, languageSetting: languageSetting)
    }

    /// Сколько звука записано, с.
    public var duration: TimeInterval {
        lock.withLock { Double(samples.count) / SpeechAudioFormat.sampleRate }
    }

    public var snapshot: (recording: SpeechRecording, samples: [Float]) {
        lock.withLock { (recording, samples) }
    }

    /// Кусок звука `SpeechAudioFormat`. С любого потока.
    public func append(_ chunk: [Float]) {
        lock.withLock {
            guard Double(samples.count) / SpeechAudioFormat.sampleRate < Self.maxDuration else {
                return
            }
            samples += chunk
        }
    }

    /// Обновление распознавателя. С любого потока.
    public func append(_ update: TranscriptUpdate, latency: TimeInterval?) {
        let time = clock() - start
        lock.withLock { recording.entries.append(SpeechRecording.Entry(time: time, latency: latency, update: update)) }
    }

    /// Сохранить в `folder` (вне репозитория) папкой speech-ГГГГММДД-ЧЧММСС; возвращает её путь.
    public func save(to folder: URL) throws -> URL {
        let (recording, samples) = snapshot
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let directory = folder.appendingPathComponent("speech-\(formatter.string(from: recording.created))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.wav(samples).write(to: directory.appendingPathComponent(SpeechRecording.audioFile), options: .atomic)
        try recording.encoded().write(to: directory.appendingPathComponent(SpeechRecording.transcriptFile), options: .atomic)
        return directory
    }

    /// WAV 16 бит моно 16 кГц.
    public static func wav(_ samples: [Float]) -> Data {
        let rate = UInt32(SpeechAudioFormat.sampleRate)
        let dataSize = UInt32(samples.count * 2)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(rate)
        append(rate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        for sample in samples {
            append(Int16(max(-1, min(1, sample)) * Float(Int16.max)))
        }
        return data
    }
}
