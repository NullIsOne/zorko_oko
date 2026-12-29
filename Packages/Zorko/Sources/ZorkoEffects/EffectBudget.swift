import Foundation

/// Время GPU эффекта, который рендерит сам. Подряд слишком долгие кадры — эффект выключается: звонок важнее.
/// Одиночные всплески (чужая нагрузка) счёт обнуляет следующий быстрый кадр.
public final class EffectBudget: @unchecked Sendable {
    /// Предел на кадр, с.
    public static let limit: TimeInterval = 0.008
    /// Столько медленных кадров подряд — отказ.
    public static let maximumSlowFrames = 30
    /// И раньше, если медленные кадры подряд заняли столько: зависший шейдер не должен стоить 30 кадров.
    public static let maximumSlowTime: TimeInterval = 1

    private let lock = NSLock()
    private var slowFrames = 0
    private var slowTime: TimeInterval = 0
    private var lockedFailure: EffectError?

    public init() {}

    public var failure: EffectError? { lock.withLock { lockedFailure } }

    /// Кадр готов за столько секунд GPU.
    public func record(_ time: TimeInterval) {
        lock.withLock {
            guard time > Self.limit else {
                slowFrames = 0
                slowTime = 0
                return
            }
            slowFrames += 1
            slowTime += time
            if lockedFailure == nil, slowFrames >= Self.maximumSlowFrames || slowTime >= Self.maximumSlowTime {
                lockedFailure = .tooSlow(milliseconds: slowTime / Double(slowFrames) * 1000, limit: Self.limit * 1000)
            }
        }
    }

    /// Рендер не удался совсем.
    public func fail(_ error: EffectError) {
        lock.withLock { lockedFailure = lockedFailure ?? error }
    }
}
