import Foundation

/// Блокирующая работа зависла дольше отведённого.
public struct OffPoolTimeout: Error, CustomStringConvertible {
    public let what: String
    public let seconds: TimeInterval

    public var description: String {
        "\(what): нет ответа за \(Int(seconds)) с"
    }
}

/// Блокирующая работа (AVFoundation: запись и чтение видео) на своём потоке, вне общего пула Swift Concurrency,
/// с ограничением по времени. Если она зависнет, тест падает с понятной причиной, а остальные тесты
/// и ограничения по времени Swift Testing продолжают работать: потоки общего пула не заняты ожиданием.
public func offPool<T: Sendable>(_ what: String, timeout: TimeInterval = 20,
                                 _ body: @escaping @Sendable () throws -> T) async throws -> T {
    let once = Once()
    return try await withCheckedThrowingContinuation { continuation in
        Thread.detachNewThread {
            let result = Result { try body() }
            if once.claim() {
                continuation.resume(with: result)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if once.claim() {
                continuation.resume(throwing: OffPoolTimeout(what: what, seconds: timeout))
            }
        }
    }
}

// MARK: - Private

/// Продолжение возобновляется один раз: кто первый — результат или таймаут.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
