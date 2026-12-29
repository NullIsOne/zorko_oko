import ZorkoCore
import ZorkoEffects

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

    /// Режим приватности: что показываем вместо человека.
    public enum Privacy: String, Codable, CaseIterable, Sendable {
        case off
        /// Заливка силуэта цветом и контур (по маске, 🟢).
        case silhouette
        /// Постеризация и комикс-фильтр человека (по маске, 🟢).
        case stylized
        /// Голограмма по глубине на Metal (только Kinect, 🔴).
        case hologram

        public var title: String {
            switch self {
            case .off: "Выкл"
            case .silhouette: "Силуэт"
            case .stylized: "Стилизация"
            case .hologram: "Голограмма"
            }
        }
    }

    public enum HologramStyle: String, Codable, CaseIterable, Sendable {
        case lines
        case points

        public var title: String { self == .lines ? "Строки" : "Точки" }
    }

    /// Окраска ночной ИК-картинки.
    public enum NightTint: String, Codable, CaseIterable, Sendable {
        case gray
        case green
        case amber

        public var title: String {
            switch self {
            case .gray: "Серый"
            case .green: "Зелёный"
            case .amber: "Янтарный"
            }
        }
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
    /// Ночной режим: Kinect в ИК плюс обработка (уровни, гамма, подавление точек проектора, тонировка).
    public var nightMode = false
    public var nightTint: NightTint = .gray
    /// Яркость ИК-проектора 1…50; nil — как выставила прошивка.
    public var irBrightness: Int?
    /// Сам включать ночной режим, когда темно. По умолчанию выключено.
    public var nightAutoSwitch = false
    public var privacy: Privacy = .off
    public var silhouetteColor = RGB(red: 0.25, green: 0.45, blue: 0.85)
    public var hologramStyle: HologramStyle = .lines
    /// Приватность в такт речи: силуэт пульсирует контуром, голограмма светится, контур стилизации вспыхивает.
    public var speechReactive = true
    /// Мягкая приватность: глаза и рот остаются видны поверх силуэта, стилизации и голограммы.
    public var showFaceFeatures = false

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
        nightMode = try container.decodeIfPresent(Bool.self, forKey: .nightMode) ?? defaults.nightMode
        nightTint = try container.decodeIfPresent(NightTint.self, forKey: .nightTint) ?? defaults.nightTint
        irBrightness = try container.decodeIfPresent(Int.self, forKey: .irBrightness)
        nightAutoSwitch = try container.decodeIfPresent(Bool.self, forKey: .nightAutoSwitch) ?? defaults.nightAutoSwitch
        // Режима «Аватар» больше нет: человека в нём закрывал силуэт.
        let wasAvatar = (try? container.decode(String.self, forKey: .privacy)) == "avatar"
        privacy = wasAvatar ? .silhouette : try container.decodeIfPresent(Privacy.self, forKey: .privacy) ?? defaults.privacy
        silhouetteColor = try container.decodeIfPresent(RGB.self, forKey: .silhouetteColor) ?? defaults.silhouetteColor
        hologramStyle = try container.decodeIfPresent(HologramStyle.self, forKey: .hologramStyle) ?? defaults.hologramStyle
        speechReactive = try container.decodeIfPresent(Bool.self, forKey: .speechReactive) ?? defaults.speechReactive
        // «Аватар» настоящие глаза и рот не показывал — после перевода в силуэт они не должны открыться сами.
        showFaceFeatures = try !wasAvatar && container.decodeIfPresent(Bool.self, forKey: .showFaceFeatures)
            ?? defaults.showFaceFeatures
    }

    /// Радиус размытия в пикселях кадра 640×480.
    public var blurRadius: Double { 4 + min(max(blurStrength, 0), 1) * 26 }

    /// Что делаем с фоном на самом деле: стена без эффекта фона — удаление (сплошной цвет).
    public var effectiveBackground: Background {
        background == .off && invisibleWall ? .remove : background
    }

    /// Силуэт и стилизация меняют человека по маске.
    public var privacyNeedsMask: Bool { privacy == .silhouette || privacy == .stylized }

    public var needsPersonMask: Bool { effectiveBackground != .off || privacyNeedsMask }
}

/// Настройки плюс то, что умеет текущий источник. Отсюда — что нужно включить: глубину, Vision.
public struct EffectsConfiguration: Equatable, Sendable {
    public var settings: EffectSettings
    /// Источник даёт глубину (Kinect).
    public var sourceHasDepth: Bool
    /// Kinect в режиме ИК: Vision на ИК-картинке почти не работает, края только по глубине.
    public var isInfrared: Bool
    /// Громкость речи для приватности в такт речи (подставляет конвейер на каждый кадр).
    public var speech: SpeechPulse
    /// Включены жесты: нужны руки и плечи (`.hands`). Жесты в 0.5 только с Kinect.
    public var wantsHands: Bool
    /// Свои эффекты пользователя по порядку: поверх фона и приватности.
    public var customEffects = CustomEffectChain()

    public init(settings: EffectSettings = EffectSettings(), sourceHasDepth: Bool = false, isInfrared: Bool = false,
                speech: SpeechPulse = .silent, wantsHands: Bool = false) {
        self.settings = settings
        self.sourceHasDepth = sourceHasDepth
        self.isInfrared = isInfrared
        self.speech = speech
        self.wantsHands = wantsHands
    }

    /// Пульс речи, если он включён в настройках.
    public var activeSpeech: SpeechPulse { settings.speechReactive ? speech : .silent }

    /// Ночная обработка работает только на ИК-картинке Kinect.
    public var isNightActive: Bool { settings.nightMode && sourceHasDepth && isInfrared }

    /// Голограмма рисуется по глубине, без неё (вебка) недоступна.
    public var isHologramActive: Bool { settings.privacy == .hologram && sourceHasDepth }

    public var isActive: Bool { settings.needsPersonMask || isNightActive || isHologramActive || hasCustomEffects }

    /// Что источник даёт своим эффектам.
    public var availableCapabilities: EffectCapabilities {
        sourceHasDepth ? [.personMask, .face, .avatarRig, .depth] : [.personMask, .face, .avatarRig]
    }

    /// Есть свои эффекты, которым хватает возможностей источника.
    public var hasCustomEffects: Bool { !customEffects.active(available: availableCapabilities).isEmpty }

    /// Насколько человека заменил аватар с телом, 0…1: вместе с аватаром плавно появляется и исчезает.
    func personReplacement(_ rig: AvatarRig?) -> Double {
        guard let rig, customEffects.active(available: availableCapabilities).contains(where: \.replacesPerson) else {
            return 0
        }
        return min(max(rig.opacity, 0), 1)
    }

    /// Маска человека нужна фону и приватности (голограмма рисуется без неё) или своим эффектам.
    public var needsPersonMask: Bool {
        (settings.needsPersonMask && !isHologramActive) || customCapabilities.contains(.personMask)
    }

    /// Kinect: маска по порогу глубины с краями от Vision (в цвете). Вебка: маска Vision,
    /// со стеной — только самый крупный человек. Голограмме нужна только глубина. Без эффектов — ничего.
    public var requirements: FrameRequirements {
        baseRequirements
            .union(showsFaceFeatures || customCapabilities.contains(.face) ? .faceLandmarks : [])
            .union(customCapabilities.contains(.avatarRig) ? .avatarRig : [])
            .union(wantsHands && sourceHasDepth ? .hands : [])
    }

    /// Мягкая приватность работает поверх силуэта, стилизации и голограммы.
    public var showsFaceFeatures: Bool {
        settings.showFaceFeatures && (settings.privacyNeedsMask || isHologramActive)
    }

    /// Откуда берётся маска человека у этого источника.
    var maskRequirements: FrameRequirements {
        if sourceHasDepth {
            return isInfrared ? [.depth] : [.depth, .personMask]
        }
        return settings.invisibleWall ? [.personMask, .largestPersonOnly] : [.personMask]
    }

    var baseRequirements: FrameRequirements {
        let depth: FrameRequirements = isHologramActive || customCapabilities.contains(.depth) ? [.depth] : []
        return needsPersonMask ? depth.union(maskRequirements) : depth
    }

    var customCapabilities: EffectCapabilities { customEffects.capabilities(available: availableCapabilities) }
}
