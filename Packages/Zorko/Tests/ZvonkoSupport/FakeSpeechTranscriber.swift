import Foundation
import ZvonkoSpeech

/// Распознаватель для тестов: запоминает звук и вызовы, выдаёт обновления по команде. Звук не распознаёт.
public final class FakeSpeechTranscriber: SpeechTranscribing, @unchecked Sendable {
    public enum Call: Equatable, Sendable {
        case start
        case finishPhrase
        case stop
    }

    public let language: SpeechLanguage

    private let lock = NSLock()
    private var lockedCalls: [Call] = []
    private var lockedSamples = 0
    private var lockedError: SpeechTranscriberError?
    private var continuation: AsyncStream<TranscriptUpdate>.Continuation?

    public init(language: SpeechLanguage = .russian, error: SpeechTranscriberError? = nil) {
        self.language = language
        lockedError = error
    }

    public var calls: [Call] { lock.withLock { lockedCalls } }
    /// Сколько сэмплов звука пришло.
    public var samples: Int { lock.withLock { lockedSamples } }
    public var isRunning: Bool { lock.withLock { continuation != nil } }

    /// `start()` будет бросать эту ошибку (nil — работать).
    public var error: SpeechTranscriberError? {
        get { lock.withLock { lockedError } }
        set { lock.withLock { lockedError = newValue } }
    }

    public func start() async throws -> AsyncStream<TranscriptUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: TranscriptUpdate.self)
        try lock.withLock {
            lockedCalls.append(.start)
            if let lockedError {
                throw lockedError
            }
            self.continuation = continuation
        }
        return stream
    }

    public func append(_ samples: [Float]) {
        lock.withLock { lockedSamples += samples.count }
    }

    public func finishPhrase() {
        lock.withLock { lockedCalls.append(.finishPhrase) }
    }

    public func stop() async {
        let continuation = lock.withLock {
            lockedCalls.append(.stop)
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.finish()
    }

    /// Выдать обновление, как будто его распознали.
    public func emit(_ update: TranscriptUpdate) {
        let continuation = lock.withLock { self.continuation }
        continuation?.yield(update)
    }

    /// Выдать текст языка этого распознавателя: слова идут подряд по 0,3 с от `start`.
    public func emit(_ text: String, isFinal: Bool, confidence: Double? = nil, start: TimeInterval = 0) {
        emit(Self.update(text, language: language, isFinal: isFinal, confidence: confidence, start: start))
    }

    /// Обновление со словами подряд по 0,3 с от `start`.
    public static func update(_ text: String, language: SpeechLanguage, isFinal: Bool, confidence: Double? = nil,
                              start: TimeInterval = 0) -> TranscriptUpdate {
        let words = text.split(separator: " ").enumerated().map { index, word in
            TranscriptWord(text: String(word), start: start + Double(index) * 0.3, end: start + Double(index + 1) * 0.3)
        }
        return TranscriptUpdate(text: text, isFinal: isFinal, language: language, words: isFinal ? words : [],
                                confidence: confidence, audioEnd: words.last?.end ?? start)
    }
}
