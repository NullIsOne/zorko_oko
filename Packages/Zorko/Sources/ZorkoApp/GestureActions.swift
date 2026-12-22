import CoreGraphics
import Foundation
import os
import ZorkoGestures
import ZorkoProcessing

/// Куда рисовать реакции: в приложении — `ReactionRenderer` конвейера, в тестах — фейк.
public protocol ReactionTarget: AnyObject {
    func trigger(_ kind: ReactionKind, at position: CGPoint?, mirrored: Bool)
}

extension ReactionRenderer: ReactionTarget {}

/// Смена источника жестом (`SourceManager`).
@MainActor
public protocol SourceSwitching: AnyObject {
    /// Следующий (`step` 1) или предыдущий (−1) источник по кругу.
    func switchSource(by step: Int)
}

/// Следующий эффект жестом (`EffectsController`).
@MainActor
public protocol EffectSwitching: AnyObject {
    func nextEffect()
}

/// «Я отошёл / Я здесь» жестом (`PresenceController`).
@MainActor
public protocol AwayToggling: AnyObject {
    func toggleManual()
}

/// Рисование в воздухе жестом (`DrawingController`).
@MainActor
public protocol DrawingToggling: AnyObject {
    var isDrawing: Bool { get }
    func toggleDrawing()
    func clearDrawing()
}

/// Что делает сработавший жест — по связкам из настроек жестов: анимация в кадре, смена камеры, эффект,
/// «Я отошёл / Я здесь», рисование или ничего. Пока идёт рисование, срабатывают только жесты «Рисовать / Хватит»
/// и «Стереть всё»: указательный палец при письме — это счёт «1», а цифры и анимации поверх надписи мешают.
@MainActor
public final class GestureActions {
    /// Реакции рисуются в фиксированном месте (снизу по центру), а не у руки: в звонок идёт не Kinect,
    /// и координаты руки на его кадре не совпадают с кадром звонка.
    public var usesFixedPosition = false

    private let reactions: any ReactionTarget
    private let bindings: () -> GestureBindings
    private weak var sources: (any SourceSwitching)?
    private weak var effects: (any EffectSwitching)?
    private weak var presence: (any AwayToggling)?
    private weak var drawing: (any DrawingToggling)?

    public init(reactions: any ReactionTarget, bindings: @escaping () -> GestureBindings = { GestureBindings() },
                sources: (any SourceSwitching)? = nil, effects: (any EffectSwitching)? = nil,
                presence: (any AwayToggling)? = nil, drawing: (any DrawingToggling)? = nil) {
        self.reactions = reactions
        self.bindings = bindings
        self.sources = sources
        self.effects = effects
        self.presence = presence
        self.drawing = drawing
    }

    public func perform(_ event: GestureEvent) {
        let action = bindings()[event.candidate.gesture].action
        if drawing?.isDrawing == true, action != .drawing, action != .clearDrawing {
            Self.log.notice("\(event.candidate.label, privacy: .public) skipped while drawing")
            return
        }
        Self.log.notice("\(event.candidate.label, privacy: .public) → \(action.rawValue, privacy: .public)")
        if let reaction = action.reaction(for: event.candidate) {
            // Эмодзи 👍 нарисован пальцами вправо от запястья; рука пальцами влево — отражаем.
            reactions.trigger(reaction, at: usesFixedPosition ? nil : event.candidate.position,
                              mirrored: event.candidate.knucklesLeft == true)
            return
        }
        switch action {
        case .nextCamera: sources?.switchSource(by: 1)
        case .previousCamera: sources?.switchSource(by: -1)
        case .nextEffect: effects?.nextEffect()
        case .away: presence?.toggleManual()
        case .drawing: drawing?.toggleDrawing()
        case .clearDrawing: drawing?.clearDrawing()
        case .ownAnimation, .thumbsUp, .confetti, .hearts, .nothing: break
        }
    }
}

// MARK: - Private

private extension GestureActions {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")
}
