import Foundation
import ZvonkoSpeech

/// Модели распознавания для тестов: каких нет, задаёт тест; загрузка идёт по командам `report`, `finish`, `fail`.
public final class FakeSpeechModels: SpeechModelProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var lockedInstalled: Set<SpeechLanguage>
    private var lockedRequests: [[SpeechLanguage]] = []
    private var lockedCancelled = 0
    private var continuation: AsyncThrowingStream<Double, any Error>.Continuation?
    private var pending: [SpeechLanguage] = []

    public init(installed: Set<SpeechLanguage> = [.russian, .english]) {
        lockedInstalled = installed
    }

    /// Какие загрузки просили.
    public var requests: [[SpeechLanguage]] { lock.withLock { lockedRequests } }
    /// Сколько загрузок бросили, не дождавшись.
    public var cancelled: Int { lock.withLock { lockedCancelled } }
    public var isDownloading: Bool { lock.withLock { continuation != nil } }
    public var installed: Set<SpeechLanguage> { lock.withLock { lockedInstalled } }

    public func missing(_ languages: [SpeechLanguage]) async throws -> [SpeechLanguage] {
        lock.withLock { languages.filter { !lockedInstalled.contains($0) } }
    }

    public func download(_ languages: [SpeechLanguage]) -> AsyncThrowingStream<Double, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Double.self)
        continuation.onTermination = { [weak self] termination in
            guard let self, case .cancelled = termination else {
                return
            }
            lock.withLock {
                lockedCancelled += 1
                self.continuation = nil
            }
        }
        lock.withLock {
            lockedRequests.append(languages)
            pending = languages
            self.continuation = continuation
        }
        return stream
    }

    /// Загрузка дошла до доли `fraction`.
    public func report(_ fraction: Double) {
        _ = lock.withLock { continuation }?.yield(fraction)
    }

    /// Загрузка закончилась: модели установлены.
    public func finish() {
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            lockedInstalled.formUnion(pending)
            return self.continuation
        }
        continuation?.yield(1)
        continuation?.finish()
    }

    /// Загрузка не удалась.
    public func fail(_ error: SpeechModelError) {
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.finish(throwing: error)
    }
}
