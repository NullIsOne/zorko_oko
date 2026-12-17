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
}
