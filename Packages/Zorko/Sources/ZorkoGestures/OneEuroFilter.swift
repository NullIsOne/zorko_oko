import Foundation
import ZorkoCore

/// Фильтр One Euro (Casiez и др., 2012): на медленных движениях сильно сглаживает дрожание точек, на быстрых
/// частота среза растёт со скоростью, и точка не запаздывает.
public struct OneEuroFilter: Sendable, Equatable {
    /// Частота среза в покое, Гц.
    public var minimumCutoff: Double
    /// Насколько частота среза растёт со скоростью (доли кадра в секунду).
    public var beta: Double
    /// Частота среза для оценки скорости, Гц.
    public var derivativeCutoff: Double

    private var value: Double?
    private var derivative: Double = 0
    private var time: Double = 0

    public init(minimumCutoff: Double = 1.5, beta: Double = 4, derivativeCutoff: Double = 1) {
        self.minimumCutoff = minimumCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    /// Новый замер в момент `time` (с); возвращает сглаженное значение.
    public mutating func filter(_ sample: Double, time: Double) -> Double {
        guard let previous = value, time > self.time else {
            value = sample
            self.time = time
            return sample
        }
        let elapsed = time - self.time
        let rawDerivative = (sample - previous) / elapsed
        derivative += Self.alpha(cutoff: derivativeCutoff, elapsed: elapsed) * (rawDerivative - derivative)
        let cutoff = minimumCutoff + beta * abs(derivative)
        let smoothed = previous + Self.alpha(cutoff: cutoff, elapsed: elapsed) * (sample - previous)
        value = smoothed
        self.time = time
        return smoothed
    }
}

// MARK: - Private

private extension OneEuroFilter {
    static func alpha(cutoff: Double, elapsed: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / elapsed)
    }
}

/// Сглаживание точек рук между распознаваниями: рука сопоставляется с прошлой (та же сторона или ближайшая
/// ладонь), каждая точка идёт через свой `OneEuroFilter`. Пропавшая рука забывается.
public struct HandSmoother: Sendable {
    /// Ладонь дальше этого (доли кадра) от прошлой — уже другая рука.
    public static let maximumJump = 0.25

    private var tracks: [Track] = []

    public init() {}

    public mutating func smooth(_ hands: [HandPose], time: Double) -> [HandPose] {
        var remaining = tracks
        var next: [Track] = []
        let result = hands.map { hand -> HandPose in
            var track = Self.takeMatch(for: hand, from: &remaining) ?? Track()
            let smoothed = track.filter(hand, time: time)
            next.append(track)
            return smoothed
        }
        tracks = next
        return result
    }
}

// MARK: - Private

private extension HandSmoother {
    struct Track: Sendable {
        var filters = [OneEuroFilter](repeating: OneEuroFilter(), count: HandPose.Joint.allCases.count * 2)
        var chirality = HandPose.Chirality.unknown
        var palm = CGPoint.zero

        mutating func filter(_ hand: HandPose, time: Double) -> HandPose {
            var result = hand
            for index in hand.points.indices where hand.points[index].isFound {
                result.points[index].x = filters[index * 2].filter(hand.points[index].x, time: time)
                result.points[index].y = filters[index * 2 + 1].filter(hand.points[index].y, time: time)
            }
            chirality = hand.chirality
            palm = hand.palmCenter
            return result
        }
    }

    static func takeMatch(for hand: HandPose, from tracks: inout [Track]) -> Track? {
        let palm = hand.palmCenter
        let candidates = tracks.indices.filter { index in
            let track = tracks[index]
            let sameSide = hand.chirality == .unknown || track.chirality == .unknown || track.chirality == hand.chirality
            return sameSide && hypot(track.palm.x - palm.x, track.palm.y - palm.y) <= maximumJump
        }
        guard let best = candidates.min(by: { lhs, rhs in
            hypot(tracks[lhs].palm.x - palm.x, tracks[lhs].palm.y - palm.y)
                < hypot(tracks[rhs].palm.x - palm.x, tracks[rhs].palm.y - palm.y)
        }) else {
            return nil
        }
        return tracks.remove(at: best)
    }
}
