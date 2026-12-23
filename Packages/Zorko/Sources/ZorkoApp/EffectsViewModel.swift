import CoreGraphics
import Foundation
import Observation
import ZorkoProcessing

/// Модель окна «Эффекты»: первый экран по новому паттерну — зависимости через `init`, без SwiftUI.
/// Пункты, которые текущий источник не умеет, остаются видны, но серые и с подсказкой.
@MainActor @Observable
public final class EffectsViewModel {
    public static let needsDepthHint = "Нужна глубина — выберите Kinect"

    /// Ошибка последнего действия (не удалось взять картинку).
    public private(set) var errorMessage: String?

    @ObservationIgnored private let effects: EffectsController
    @ObservationIgnored private let output: OutputController

    public init(effects: EffectsController, output: OutputController) {
        self.effects = effects
        self.output = output
    }

    public var preview: CGImage? { output.preview }

    /// «Зеркальное превью»: только превью, кадр собеседнику не меняется.
    public var mirrorsPreview: Bool {
        get { output.mirrorsPreview }
        set { output.mirrorsPreview = newValue }
    }

    /// Окно «Эффекты» открыли или закрыли: превью нужно, только пока его видно.
    public func previewVisibilityChanged(_ isVisible: Bool) {
        output.previewVisibilityChanged(isVisible)
    }

    // MARK: - Фон

    public var background: EffectSettings.Background {
        get { effects.settings.background }
        set { effects.settings.background = newValue }
    }

    public var blurStrength: Double {
        get { effects.settings.blurStrength }
        set { effects.settings.blurStrength = newValue }
    }

    public var replacement: EffectSettings.Replacement {
        get { effects.settings.replacement }
        set { effects.settings.replacement = newValue }
    }

    public var removeColor: EffectSettings.RGB {
        get { effects.settings.removeColor }
        set { effects.settings.removeColor = newValue }
    }

    public var builtInBackgrounds: [EffectSettings.BuiltInBackground] { EffectSettings.BuiltInBackground.allCases }

    /// Своя картинка, если её уже выбирали.
    public var customBackground: EffectSettings.Replacement? {
        guard case .file = effects.settings.replacement else {
            return nil
        }
        return effects.settings.replacement
    }

    public func chooseBackground(_ url: URL) {
        do {
            try effects.importBackground(from: url)
            errorMessage = nil
        } catch {
            errorMessage = "Не удалось взять картинку: \(error.localizedDescription)"
        }
    }

    // MARK: - Глубина и «невидимая стена»

    public var depthAvailable: Bool { effects.sourceHasDepth }

    /// Порог глубины, см. Без глубины ползунок серый.
    public var depthThreshold: Double {
        get { effects.settings.depthThreshold }
        set { effects.settings.depthThreshold = newValue }
    }

    public var depthThresholdRange: ClosedRange<Double> { EffectSettings.depthThresholdRange }

    public var depthHint: String? { depthAvailable ? nil : Self.needsDepthHint }

    public var invisibleWall: Bool {
        get { effects.settings.invisibleWall }
        set { effects.settings.invisibleWall = newValue }
    }

    /// 🟡 На вебке стена работает упрощённо.
    public var wallIsSimplified: Bool { !depthAvailable }

    public var wallHint: String {
        depthAvailable
            ? "Всё дальше границы исчезает, даже люди за спиной"
            : "Без глубины: в кадре остаётся только самый крупный человек"
    }

    /// Откуда маска человека — чтобы было понятно, почему края такие.
    public var maskSourceText: String {
        if depthAvailable {
            return effects.isInfrared ? "Маска: глубина Kinect (в ИК без Vision)" : "Маска: глубина Kinect, края — Vision"
        }
        return "Маска: сегментация Vision, без глубины"
    }

    public var isBlurStrengthEnabled: Bool { effects.settings.effectiveBackground == .blur }

    // MARK: - Ночной режим

    public static let needsKinectHint = "Нужен Kinect: ночной режим работает через ИК-камеру"

    /// Ночной режим — только Kinect (ИК-камера).
    public var nightAvailable: Bool { effects.sourceHasDepth }

    public var nightHint: String? { nightAvailable ? nil : Self.needsKinectHint }

    public var nightMode: Bool {
        get { effects.settings.nightMode }
        set { effects.settings.nightMode = newValue }
    }

    public var nightTint: EffectSettings.NightTint {
        get { effects.settings.nightTint }
        set { effects.settings.nightTint = newValue }
    }

    public var nightTints: [EffectSettings.NightTint] { EffectSettings.NightTint.allCases }

    public static let irBrightnessRange: ClosedRange<Double> = 1 ... 50
    /// Яркость ИК-проектора до первой настройки: прошивку не трогаем, ползунок стоит на максимуме.
    public static let defaultIRBrightness = 50

    /// Тусклее проектор — меньше точек на ночной картинке, но хуже глубина.
    public var irBrightness: Double {
        get { Double(effects.settings.irBrightness ?? Self.defaultIRBrightness) }
        set { effects.settings.irBrightness = Int(newValue.rounded()) }
    }

    public var nightAutoSwitch: Bool {
        get { effects.settings.nightAutoSwitch }
        set { effects.settings.nightAutoSwitch = newValue }
    }

    /// «Темно — включить ночной режим?»
    public var showsDarkHint: Bool { effects.darkHint }

    public func enableNightMode() {
        effects.settings.nightMode = true
    }

    // MARK: - Приватность

    public static let needsDepthForHologramHint = "Голограмме нужна глубина — выберите Kinect"

    public var privacy: EffectSettings.Privacy {
        get { effects.settings.privacy }
        set { effects.settings.privacy = newValue }
    }

    public var privacyModes: [EffectSettings.Privacy] { EffectSettings.Privacy.allCases }

    public var hologramAvailable: Bool { effects.sourceHasDepth }

    /// Голограмма выбрана, а глубины нет: эффект не работает, объясняем почему.
    public var privacyHint: String? {
        privacy == .hologram && !hologramAvailable ? Self.needsDepthForHologramHint : nil
    }

    public var silhouetteColor: EffectSettings.RGB {
        get { effects.settings.silhouetteColor }
        set { effects.settings.silhouetteColor = newValue }
    }

    public var hologramStyle: EffectSettings.HologramStyle {
        get { effects.settings.hologramStyle }
        set { effects.settings.hologramStyle = newValue }
    }

    public var hologramStyles: [EffectSettings.HologramStyle] { EffectSettings.HologramStyle.allCases }

    /// Силуэт, стилизация и голограмма двигаются в такт речи (громкость любого микрофона).
    public var speechReactive: Bool {
        get { effects.settings.speechReactive }
        set { effects.settings.speechReactive = newValue }
    }

    /// Мягкая приватность: глаза и рот видны поверх силуэта, стилизации и голограммы.
    public var showFaceFeatures: Bool {
        get { effects.settings.showFaceFeatures }
        set { effects.settings.showFaceFeatures = newValue }
    }

    /// Голограмма заменяет весь кадр, поэтому фон и стена при ней не действуют.
    public var backgroundOverridden: Bool { privacy == .hologram && hologramAvailable }
}
