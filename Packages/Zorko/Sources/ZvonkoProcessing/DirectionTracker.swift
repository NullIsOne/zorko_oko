import Foundation
import ZorkoCore

/// Что показывать как направление звука. Сырые оценки GCC-PHAT (раз в 32 мс) прыгают от шума и отражений,
/// поэтому: берём их только во время речи и при уверенности не ниже `minimumConfidence`, по последним
/// `window` принятым — медиана (выбросы не проходят), к ней плавно (`smoothingTime`). В паузе направление
/// держится `holdTime`, потом плавно гаснет за `fadeTime`. В `confidence` результата — видимость 0…1.
public struct DirectionTracker: Sendable {
    public static let minimumConfidence = 0.3
    public static let window = 5
    public static let smoothingTime: TimeInterval = 0.25
    public static let holdTime: TimeInterval = 1.5
    public static let fadeTime: TimeInterval = 1.5

    private var recent: [Double] = []
    private var shown: Double?
    private var sinceAccepted: TimeInterval = 0

    public init() {}

    /// Новый кусок длительностью `duration`; `estimate` — свежая оценка (если окно набралось), `speaking` — VAD.
    public mutating func update(_ estimate: SoundDirection?, speaking: Bool, duration: TimeInterval) -> SoundDirection? {
        if let estimate, speaking, estimate.confidence >= Self.minimumConfidence {
            recent.append(estimate.degrees)
            if recent.count > Self.window {
                recent.removeFirst(recent.count - Self.window)
            }
            sinceAccepted = 0
        } else {
            sinceAccepted += duration
        }
        guard !recent.isEmpty else {
            return nil
        }
        let target = recent.sorted()[recent.count / 2]
        if let current = shown, sinceAccepted < Self.holdTime {
            let k = 1 - exp(-duration / Self.smoothingTime)
            shown = current + (target - current) * k
        } else if shown == nil {
            shown = target
        }
        guard let shown else {
            return nil
        }
        let fade = sinceAccepted <= Self.holdTime ? 1 : 1 - (sinceAccepted - Self.holdTime) / Self.fadeTime
        guard fade > 0 else {
            reset()
            return nil
        }
        return SoundDirection(degrees: shown, confidence: fade)
    }

    public mutating func reset() {
        recent = []
        shown = nil
        sinceAccepted = 0
    }
}
