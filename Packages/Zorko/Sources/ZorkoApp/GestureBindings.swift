import ZorkoGestures
import ZorkoProcessing

/// Что делает жест. Список расширяемый: в 0.6 добавился мьют микрофона. Хранится строкой;
/// незнакомое значение (настройки из более новой версии) читается как своя анимация.
public enum GestureAction: String, Codable, CaseIterable, Sendable {
    /// Своя анимация жеста: 👍, конфетти у ✌️, сердца у сердечка, цифра у счёта, 👈 или 👉 у свайпа, салют
    /// у хлопка; у бургера и предмета на ладони — то, что держится в кадре, пока держат жест.
    case ownAnimation
    case thumbsUp
    case confetti
    case hearts
    case fireworks
    case nextCamera
    case previousCamera
    /// Следующий эффект фона по кругу: выкл → размытие → замена → удаление.
    case nextEffect
    /// «Я отошёл / Я здесь».
    case away
    /// Включить или выключить рисование в воздухе.
    case drawing
    /// Стереть весь рисунок (рисование продолжается).
    case clearDrawing
    /// Мьют / анмьют «Zvonko Microphone». По умолчанию ни на один жест не назначено.
    case mute
    case nothing

    public var title: String {
        switch self {
        case .ownAnimation: "Своя анимация"
        case .thumbsUp: "Анимация 👍"
        case .confetti: "Конфетти"
        case .hearts: "Сердца"
        case .fireworks: "Салют"
        case .nextCamera: "Следующая камера"
        case .previousCamera: "Предыдущая камера"
        case .nextEffect: "Следующий эффект"
        case .away: "Я отошёл / Я здесь"
        case .drawing: "Рисовать / Хватит"
        case .clearDrawing: "Стереть всё"
        case .mute: "Микрофон: выключить / включить"
        case .nothing: "Ничего"
        }
    }

    /// Анимация в кадре для жеста; nil — действие не анимация.
    public func reaction(for candidate: GestureCandidate) -> ReactionKind? {
        switch self {
        case .ownAnimation: Self.ownReaction(for: candidate)
        case .thumbsUp: .thumbsUp
        case .confetti: .confetti
        case .hearts: .hearts
        case .fireworks: .fireworks
        case .nextCamera, .previousCamera, .nextEffect, .away, .drawing, .clearDrawing, .mute, .nothing: nil
        }
    }

    /// Своя анимация жеста; nil — жест держит в кадре 🍔 или предмет (`GestureActions.update`).
    public static func ownReaction(for candidate: GestureCandidate) -> ReactionKind? {
        switch candidate.gesture {
        case .thumbsUp: .thumbsUp
        case .victory: .confetti
        case .heart: .hearts
        case .count: .number(candidate.count ?? 0)
        // Свайп вправо (у пользователя) в кадре идёт влево.
        case .swipeLeft: .swipe(leftInFrame: false)
        case .swipeRight: .swipe(leftInFrame: true)
        case .clap: .fireworks
        case .burger, .palmItem: nil
        }
    }
}

/// Включён ли жест и что он делает.
public struct GestureBinding: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var action: GestureAction

    public init(enabled: Bool = true, action: GestureAction = .ownAnimation) {
        self.enabled = enabled
        self.action = action
    }

    enum CodingKeys: String, CodingKey {
        case enabled, action
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let action = try container.decodeIfPresent(String.self, forKey: .action)
        self.action = action.flatMap(GestureAction.init(rawValue:)) ?? .ownAnimation
    }
}

/// Связки «жест → действие». Жест без записи — по умолчанию: включён, своя анимация, а свайп влево и вправо —
/// предыдущая и следующая камера. У счёта выбора действия нет: он всегда показывает цифру, а действие из старых
/// настроек не читается.
public struct GestureBindings: Codable, Equatable, Sendable {
    /// По `Gesture.rawValue`: словарь со строковыми ключами хранится в JSON объектом.
    private var bindings: [String: GestureBinding]

    public init(_ bindings: [Gesture: GestureBinding] = [:]) {
        self.bindings = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
    }

    public init(from decoder: Decoder) throws {
        bindings = try decoder.singleValueContainer().decode([String: GestureBinding].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bindings)
    }

    public subscript(gesture: Gesture) -> GestureBinding {
        get { Self.fixed(bindings[gesture.rawValue] ?? Self.defaultBinding(for: gesture), for: gesture) }
        set { bindings[gesture.rawValue] = Self.fixed(newValue, for: gesture) }
    }

    /// Можно ли выбрать жесту действие; счёт самодостаточный — только «вкл / выкл».
    public static func choosesAction(_ gesture: Gesture) -> Bool {
        gesture != .count
    }

    /// Связка по умолчанию: свайпы переключают камеры, остальные жесты — своя анимация.
    public static func defaultBinding(for gesture: Gesture) -> GestureBinding {
        switch gesture {
        case .swipeLeft: GestureBinding(action: .previousCamera)
        case .swipeRight: GestureBinding(action: .nextCamera)
        case .thumbsUp, .victory, .heart, .count, .burger, .palmItem, .clap: GestureBinding()
        }
    }

    /// Включённые жесты — для распознавателя.
    public var enabledGestures: Set<Gesture> {
        Set(Gesture.allCases.filter { self[$0].enabled })
    }
}

// MARK: - Private

private extension GestureBindings {
    static func fixed(_ binding: GestureBinding, for gesture: Gesture) -> GestureBinding {
        choosesAction(gesture) ? binding : GestureBinding(enabled: binding.enabled, action: .ownAnimation)
    }
}
