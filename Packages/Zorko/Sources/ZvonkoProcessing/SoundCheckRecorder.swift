import Foundation
import ZorkoCore

/// Запись для «Проверить звук»: то, что уходит в звонок, — после всей обработки и смены голоса, моно 48 кГц.
/// Только в памяти, не дольше `maxDuration`; лишнее отбрасывается. Пишет поток конвейера, читает главный.
public final class SoundCheckRecorder: @unchecked Sendable {
    public static let maxDuration: TimeInterval = 5

    public let capacity: Int

    private let lock = NSLock()
    private var lockedSamples: [Float] = []
    private var lockedRecording = false

    public init(maxDuration: TimeInterval = SoundCheckRecorder.maxDuration) {
        capacity = Int(maxDuration * AudioSinkFormat.sampleRate)
    }

    /// Начать запись заново.
    public func start() {
        lock.withLock {
            lockedSamples = []
            lockedSamples.reserveCapacity(capacity)
            lockedRecording = true
        }
    }

    /// Закончить и забрать запись.
    @discardableResult
    public func stop() -> [Float] {
        lock.withLock {
            lockedRecording = false
            let samples = lockedSamples
            lockedSamples = []
            return samples
        }
    }

    public var isRecording: Bool { lock.withLock { lockedRecording } }

    /// Набрано `maxDuration`.
    public var isFull: Bool { lock.withLock { lockedSamples.count >= capacity } }

    public var duration: TimeInterval {
        lock.withLock { Double(lockedSamples.count) / AudioSinkFormat.sampleRate }
    }

    /// С потока конвейера.
    public func append(_ samples: UnsafeBufferPointer<Float>) {
        lock.withLock {
            guard lockedRecording else {
                return
            }
            let room = capacity - lockedSamples.count
            if room > 0 {
                lockedSamples.append(contentsOf: samples.prefix(room))
            }
        }
    }
}
