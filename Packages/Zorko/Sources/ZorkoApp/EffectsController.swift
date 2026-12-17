import Foundation
import Observation
import os
import ZorkoInput
import ZorkoProcessing

/// Куда уходят настройки эффектов: в приложении — `FramePipeline`, в тестах — фейк.
public protocol EffectsTarget: AnyObject {
    var effectsConfiguration: EffectsConfiguration { get set }
}

extension FramePipeline: EffectsTarget {}

/// Эффекты: настройки из окна «Эффекты» плюс возможности текущего источника. Решает, что включить:
/// поток глубины Kinect и распознавание Vision работают, только когда активный эффект их требует.
@MainActor @Observable
public final class EffectsController {
    /// Средняя яркость цветного кадра ниже этой — темно (0…1).
    nonisolated static let darkThreshold = 0.12
    /// Выше этой — снова светло (зазор против дребезга).
    nonisolated static let brightThreshold = 0.18
    /// Сколько секунд должно быть темно, чтобы показать подсказку.
    nonisolated static let darkDelay: TimeInterval = 3

    public var settings: EffectSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.effects = settings
            apply()
            if settings.nightMode != oldValue.nightMode {
                onNightModeChange?(settings.nightMode)
            }
        }
    }

    public private(set) var configuration = EffectsConfiguration()
    /// Темно, а ночной режим выключен: показываем «Темно — включить ночной режим?».
    public private(set) var darkHint = false

    /// Ночной режим включили или выключили: Kinect переходит в ИК или обратно в цвет.
    @ObservationIgnored public var onNightModeChange: ((Bool) -> Void)?

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let target: any EffectsTarget
    @ObservationIgnored private let kinect: any HasInfraredProjector & ProvidesDepth
    @ObservationIgnored private let backgroundsDirectory: URL
    @ObservationIgnored private var darkSince: TimeInterval?

    /// `backgroundsDirectory` — куда копируется своя картинка фона (Application Support).
    public init(store: SettingsStore, target: any EffectsTarget, kinect: any HasInfraredProjector & ProvidesDepth,
                backgroundsDirectory: URL = EffectsController.defaultBackgroundsDirectory) {
        self.store = store
        self.target = target
        self.kinect = kinect
        self.backgroundsDirectory = backgroundsDirectory
        self.settings = store.effects
        apply()
    }

    public nonisolated static var defaultBackgroundsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Zorko Oko/Backgrounds", isDirectory: true)
    }

    public var sourceHasDepth: Bool { configuration.sourceHasDepth }
    public var isInfrared: Bool { configuration.isInfrared }

    /// Источник сменился или Kinect переключил «Цвет / ИК».
    public func sourceChanged(hasDepth: Bool, isInfrared: Bool) {
        guard hasDepth != configuration.sourceHasDepth || isInfrared != configuration.isInfrared else {
            return
        }
        configuration.sourceHasDepth = hasDepth
        configuration.isInfrared = isInfrared
        apply()
        if !hasDepth || isInfrared {
            darkSince = nil
            darkHint = false
        }
    }

    /// Средняя яркость цветного кадра (из конвейера). Темно дольше `darkDelay` с Kinect в цвете —
    /// подсказка, а с автопереключением — сразу ночной режим. В ИК яркость не приходит.
    public func brightnessChanged(_ brightness: Double, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard configuration.sourceHasDepth, !configuration.isInfrared, !settings.nightMode else {
            darkSince = nil
            darkHint = false
            return
        }
        if brightness >= Self.brightThreshold {
            darkSince = nil
            darkHint = false
            return
        }
        guard brightness < Self.darkThreshold else {
            return
        }
        let since = darkSince ?? now
        darkSince = since
        guard now - since >= Self.darkDelay else {
            return
        }
        if settings.nightAutoSwitch {
            Self.log.notice("dark (\(brightness, format: .fixed(precision: 2))), night mode on automatically")
            settings.nightMode = true
        } else {
            darkHint = true
        }
    }

    /// Своя картинка фона: копия в Application Support (оригинал можно удалить или переместить),
    /// затем включается замена фона.
    public func importBackground(from url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: backgroundsDirectory, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "img" : url.pathExtension.lowercased()
        let destination = backgroundsDirectory.appendingPathComponent("custom-\(UUID().uuidString).\(ext)")
        try fileManager.copyItem(at: url, to: destination)
        let previous = settings.replacement
        settings.replacement = .file(path: destination.path)
        settings.background = .replace
        if case .file(let oldPath) = previous, oldPath.hasPrefix(backgroundsDirectory.path) {
            try? fileManager.removeItem(atPath: oldPath)
        }
    }
}

// MARK: - Private

private extension EffectsController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "effects")

    func apply() {
        configuration.settings = settings
        target.effectsConfiguration = configuration
        let requirements = configuration.requirements
        kinect.depthEnabled = requirements.contains(.depth)
        if let brightness = settings.irBrightness {
            kinect.irBrightness = brightness
        }
        let background = configuration.settings.effectiveBackground.rawValue
        Self.log.notice("effects \(background, privacy: .public), requirements \(requirements.rawValue)")
    }
}
