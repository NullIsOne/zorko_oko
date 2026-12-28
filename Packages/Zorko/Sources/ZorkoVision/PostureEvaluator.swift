import Foundation

/// Насколько заметная сутулость считается сутулостью.
public enum PostureSensitivity: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high

    /// Порог для положения того же вида, что эталон.
    public func threshold(for position: PosturePosition) -> PostureDeviation {
        let base = switch position {
        case .depth: PostureDeviation(drop: 5, closer: 3)
        case .face: PostureDeviation(drop: 0.10, closer: 0.05)
        }
        return PostureDeviation(drop: base.drop * scale, closer: base.closer * scale)
    }
}

public enum PostureState: String, Codable, Sendable {
    /// Эталона нет: сравнивать не с чем.
    case noReference
    /// Лица не видно — ни хорошо, ни плохо.
    case notVisible
    case good
    case bad
}

/// Оценка в один момент — для окна, значка и отладки.
public struct PostureReading: Equatable, Sendable {
    public var time: TimeInterval
    public var state: PostureState
    /// Сглаженное положение головы; nil — сейчас не видно.
    public var position: PosturePosition?
    public var deviation: PostureDeviation?
    public var threshold: PostureDeviation?
    /// Сколько уже длится сутулость, с (до `badAfter` она ещё не считается плохой позой).
    public var slouchingFor: TimeInterval

    public init(time: TimeInterval, state: PostureState, position: PosturePosition? = nil, deviation: PostureDeviation? = nil,
                threshold: PostureDeviation? = nil, slouchingFor: TimeInterval = 0) {
        self.time = time
        self.state = state
        self.position = position
        self.deviation = deviation
        self.threshold = threshold
        self.slouchingFor = slouchingFor
    }
}

/// Сутулится ли человек: сглаженное положение головы против эталона. Сутулость — голова ниже эталона больше
/// порога И ближе к камере (у вебки — лицо крупнее). Плохой поза становится после `badAfter` секунд сутулости,
/// хорошей — после `goodAfter` секунд ровно; выпрямление короче `goodAfter` отсчёт сутулости не сбрасывает.
/// Время приходит снаружи, своих часов нет.
public struct PostureEvaluator: Sendable {
    public static let badAfter: TimeInterval = 30
    public static let goodAfter: TimeInterval = 3
    /// Лица нет дольше — «не видно».
    public static let lostAfter: TimeInterval = 3
    /// Лицо вернулось раньше — продолжается прежнее состояние (человек отвернулся), позже — всё сначала.
    public static let resumeWithin: TimeInterval = 30
    /// Окно медианы.
    public static let smoothing: TimeInterval = 2
    /// Начавшаяся сутулость кончается ниже этой доли порога: на самой границе состояние не дрожит.
    public static let release = 0.7

    public var sensitivity: PostureSensitivity
    public private(set) var state = PostureState.noReference

    private var reference: PostureReference?
    private var window: [PostureSample] = []
    private var lastSeenAt: TimeInterval?
    private var stateBeforeLoss: PostureState?
    private var isSlouching = false
    private var slouchingSince: TimeInterval?
    private var straightSince: TimeInterval?

    public init(sensitivity: PostureSensitivity = .medium) {
        self.sensitivity = sensitivity
    }

    /// Источник сменился: прежние положения с новыми не сравнимы.
    public mutating func reset() {
        self = PostureEvaluator(sensitivity: sensitivity)
    }

    /// `sample` — новый образец или nil: лица на кадре нет либо кадров нет вовсе.
    public mutating func update(_ sample: PostureSample?, reference: PostureReference?, time: TimeInterval) -> PostureReading {
        if reference != self.reference || state == .noReference && reference != nil {
            self.reference = reference
            restart()
            state = reference == nil ? .noReference : .notVisible
        }
        guard let sample else {
            lose(at: time)
            return PostureReading(time: time, state: state, slouchingFor: slouchingFor(time))
        }
        let previouslySeenAt = lastSeenAt
        lastSeenAt = time
        window.append(sample)
        window.removeAll { time - $0.time > Self.smoothing }
        let position = PosturePosition.median(window.map(\.position)) ?? sample.position
        guard let reference else {
            return PostureReading(time: time, state: .noReference, position: position)
        }
        guard let deviation = position.deviation(from: reference.position) else {
            // Эталон снят другим способом: как будто его нет.
            state = .noReference
            return PostureReading(time: time, state: state, position: position)
        }
        if state == .notVisible {
            resume(seenAt: previouslySeenAt, time: time)
        }
        let threshold = sensitivity.threshold(for: reference.position)
        judge(deviation, threshold: threshold, time: time)
        return PostureReading(time: time, state: state, position: position, deviation: deviation, threshold: threshold,
                              slouchingFor: slouchingFor(time))
    }
}

// MARK: - Private

private extension PostureSensitivity {
    var scale: Double {
        switch self {
        case .low: 1.5
        case .medium: 1
        case .high: 0.7
        }
    }
}

private extension PostureEvaluator {
    mutating func restart() {
        stateBeforeLoss = nil
        isSlouching = false
        slouchingSince = nil
        straightSince = nil
    }

    mutating func lose(at time: TimeInterval) {
        guard state == .good || state == .bad, let lastSeenAt, time - lastSeenAt > Self.lostAfter else {
            return
        }
        stateBeforeLoss = state
        state = .notVisible
    }

    mutating func resume(seenAt: TimeInterval?, time: TimeInterval) {
        if let seenAt, let before = stateBeforeLoss, time - seenAt <= Self.resumeWithin {
            state = before
            stateBeforeLoss = nil
        } else {
            restart()
            state = .good
        }
    }

    mutating func judge(_ deviation: PostureDeviation, threshold: PostureDeviation, time: TimeInterval) {
        let share = isSlouching ? Self.release : 1
        isSlouching = deviation.drop > threshold.drop * share && deviation.closer > threshold.closer * share
        if isSlouching {
            straightSince = nil
            let since = slouchingSince ?? time
            slouchingSince = since
            if time - since >= Self.badAfter {
                state = .bad
            }
        } else {
            let since = straightSince ?? time
            straightSince = since
            if time - since >= Self.goodAfter {
                slouchingSince = nil
                state = .good
            }
        }
    }

    func slouchingFor(_ time: TimeInterval) -> TimeInterval {
        slouchingSince.map { time - $0 } ?? 0
    }
}
