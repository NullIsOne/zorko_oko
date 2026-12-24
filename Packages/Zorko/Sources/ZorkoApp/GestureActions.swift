import CoreGraphics
import Foundation
import os
import ZorkoGestures
import ZorkoProcessing
import ZvonkoKit

/// Куда рисовать реакции: в приложении — `ReactionRenderer` конвейера, в тестах — фейк.
public protocol ReactionTarget: AnyObject {
    func trigger(_ kind: ReactionKind, at position: CGPoint?, mirrored: Bool)
    /// Показать или подвинуть то, что держится в кадре; `size` — доля высоты кадра.
    func showSticker(_ sticker: Sticker, at position: CGPoint?, size: Double)
    func hideSticker()
    /// То, что держится, раздавлено: сжимается и рассыпается искрами.
    func crushSticker()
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

/// Мьют «Zvonko Microphone» жестом (`AudioController`).
@MainActor
public protocol MicrophoneMuting: AnyObject {
    func toggleMute()
}

extension AudioController: MicrophoneMuting {}

/// Что делает сработавший жест — по связкам из настроек жестов: анимация в кадре, смена камеры, эффект,
/// «Я отошёл / Я здесь», рисование, мьют микрофона или ничего. Пока идёт рисование, срабатывают только жесты «Рисовать / Хватит»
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
    private weak var microphone: (any MicrophoneMuting)?
    private let stickers: (Gesture) -> Sticker?
    private var showsSticker = false

    public init(reactions: any ReactionTarget, bindings: @escaping () -> GestureBindings = { GestureBindings() },
                sources: (any SourceSwitching)? = nil, effects: (any EffectSwitching)? = nil,
                presence: (any AwayToggling)? = nil, drawing: (any DrawingToggling)? = nil,
                microphone: (any MicrophoneMuting)? = nil,
                stickers: @escaping (Gesture) -> Sticker? = GestureActions.defaultSticker) {
        self.reactions = reactions
        self.bindings = bindings
        self.sources = sources
        self.effects = effects
        self.presence = presence
        self.drawing = drawing
        self.microphone = microphone
        self.stickers = stickers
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
        case .mute: microphone?.toggleMute()
        // Бургер и предмет на ладони держатся в кадре — это `update`.
        case .ownAnimation, .thumbsUp, .confetti, .hearts, .fireworks, .nothing: break
        }
    }
}

public extension GestureActions {
    /// Бургер — 🍔; предмет на ладони приходит из настроек.
    nonisolated static func defaultSticker(for gesture: Gesture) -> Sticker? {
        gesture == .burger ? .emoji("🍔") : nil
    }

    /// Каждый шаг распознавания: пока держат бургер или предмет на руке (действие — своя анимация), 🍔 или
    /// предмет следуют за руками; отпустили — гаснет, кулак раздавил предмет — рассыпается искрами. 🍔 — между ладонями размером с расстояние между ними,
    /// предмет — над ладонью размером в полторы ладони.
    func update(_ step: GestureStep) {
        if step.crushed != nil, showsSticker {
            reactions.crushSticker()
            showsSticker = false
            return
        }
        guard let held = step.held, drawing?.isDrawing != true,
              bindings()[held.gesture] == GestureBinding(enabled: true, action: .ownAnimation),
              let sticker = stickers(held.gesture), let size = held.size else {
            if showsSticker {
                reactions.hideSticker()
                showsSticker = false
            }
            return
        }
        var position = held.position
        var height = size * 0.9
        if held.gesture == .palmItem {
            height = size * 1.5
            position.y -= height * 0.6
        }
        reactions.showSticker(sticker, at: usesFixedPosition ? nil : position, size: height)
        showsSticker = true
    }
}

// MARK: - Private

private extension GestureActions {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")
}
