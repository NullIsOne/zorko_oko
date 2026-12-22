import CoreGraphics
import Foundation
import ZorkoGestures
import ZorkoProcessing

/// Куда рисовать реакции: в приложении — `ReactionRenderer` конвейера, в тестах — фейк.
public protocol ReactionTarget: AnyObject {
    func trigger(_ kind: ReactionKind, at position: CGPoint?)
}

extension ReactionRenderer: ReactionTarget {}

/// Что делает сработавший жест. Сейчас у каждого жеста своя анимация в кадре.
@MainActor
public final class GestureActions {
    /// Реакции рисуются в фиксированном месте (снизу по центру), а не у руки: в звонок идёт не Kinect,
    /// и координаты руки на его кадре не совпадают с кадром звонка.
    public var usesFixedPosition = false

    private let reactions: any ReactionTarget

    public init(reactions: any ReactionTarget) {
        self.reactions = reactions
    }

    public func perform(_ event: GestureEvent) {
        reactions.trigger(Self.reaction(for: event.candidate), at: usesFixedPosition ? nil : event.candidate.position)
    }

    /// Своя анимация жеста.
    public nonisolated static func reaction(for candidate: GestureCandidate) -> ReactionKind {
        switch candidate.gesture {
        case .thumbsUp: .thumbsUp
        case .victory: .confetti
        case .heart: .hearts
        case .count: .number(candidate.count ?? 0)
        }
    }
}
