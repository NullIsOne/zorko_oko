import ZorkoCore

/// Настройки эффектов из окна «Эффекты». Хранятся в `SettingsStore` как JSON; новые поля этапов 0.2+
/// читаются с умолчаниями, поэтому старые настройки не теряются.
public struct EffectSettings: Codable, Equatable, Sendable {
    public enum Background: String, Codable, CaseIterable, Sendable {
        case off
        case blur
        case replace
        case remove

        public var title: String {
            switch self {
            case .off: "Выкл"
            case .blur: "Размытие"
            case .replace: "Замена"
            case .remove: "Удаление"
            }
        }
    }

    /// Встроенные фоны рисуются Core Image, без картинок в репозитории.
    public enum BuiltInBackground: String, Codable, CaseIterable, Sendable {
        case dusk
        case sea

        public var title: String {
            switch self {
            case .dusk: "Сумерки"
            case .sea: "Море"
            }
        }
    }

    public enum Replacement: Codable, Equatable, Hashable, Sendable {
        case builtIn(BuiltInBackground)
        /// Своя картинка: копия в Application Support (путь к копии).
        case file(path: String)
    }

    public struct RGB: Codable, Equatable, Hashable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public static let depthThresholdRange: ClosedRange<Double> = 50 ... 250
    public static let defaultDepthThreshold: Double = 120

    public var background: Background = .off
    /// Сила размытия 0…1.
    public var blurStrength: Double = 0.5
    public var replacement: Replacement = .builtIn(.dusk)
    public var removeColor = RGB(red: 0.12, green: 0.13, blue: 0.16)
    /// Граница по глубине (Kinect), см.
    public var depthThreshold: Double = Self.defaultDepthThreshold
    /// «Невидимая стена»: всё дальше границы исчезает (вебка — остаётся только самый крупный человек).
    public var invisibleWall = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = EffectSettings()
        background = try container.decodeIfPresent(Background.self, forKey: .background) ?? defaults.background
        blurStrength = try container.decodeIfPresent(Double.self, forKey: .blurStrength) ?? defaults.blurStrength
        replacement = try container.decodeIfPresent(Replacement.self, forKey: .replacement) ?? defaults.replacement
        removeColor = try container.decodeIfPresent(RGB.self, forKey: .removeColor) ?? defaults.removeColor
        depthThreshold = try container.decodeIfPresent(Double.self, forKey: .depthThreshold) ?? defaults.depthThreshold
        invisibleWall = try container.decodeIfPresent(Bool.self, forKey: .invisibleWall) ?? defaults.invisibleWall
    }

    /// Радиус размытия в пикселях кадра 640×480.
    public var blurRadius: Double { 4 + min(max(blurStrength, 0), 1) * 26 }

    /// Что делаем с фоном на самом деле: стена без эффекта фона — удаление (сплошной цвет).
    public var effectiveBackground: Background {
        background == .off && invisibleWall ? .remove : background
    }

    public var needsPersonMask: Bool { effectiveBackground != .off }
}

/// Настройки плюс то, что умеет текущий источник. Отсюда — что нужно включить: глубину, Vision.
public struct EffectsConfiguration: Equatable, Sendable {
    public var settings: EffectSettings
    /// Источник даёт глубину (Kinect).
    public var sourceHasDepth: Bool
    /// Kinect в режиме ИК: Vision на ИК-картинке почти не работает, края только по глубине.
    public var isInfrared: Bool

    public init(settings: EffectSettings = EffectSettings(), sourceHasDepth: Bool = false, isInfrared: Bool = false) {
        self.settings = settings
        self.sourceHasDepth = sourceHasDepth
        self.isInfrared = isInfrared
    }

    public var isActive: Bool { settings.needsPersonMask }

    /// Kinect: маска по порогу глубины с краями от Vision (в цвете). Вебка: маска Vision,
    /// со стеной — только самый крупный человек. Без эффектов — ничего.
    public var requirements: FrameRequirements {
        guard settings.needsPersonMask else {
            return []
        }
        if sourceHasDepth {
            return isInfrared ? [.depth] : [.depth, .personMask]
        }
        return settings.invisibleWall ? [.personMask, .largestPersonOnly] : [.personMask]
    }
}
