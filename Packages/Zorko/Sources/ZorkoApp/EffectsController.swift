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
    public var settings: EffectSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.effects = settings
            apply()
        }
    }

    public private(set) var configuration = EffectsConfiguration()

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let target: any EffectsTarget
    @ObservationIgnored private let depthDevice: any ProvidesDepth
    @ObservationIgnored private let backgroundsDirectory: URL

    /// `backgroundsDirectory` — куда копируется своя картинка фона (Application Support).
    public init(store: SettingsStore, target: any EffectsTarget, depthDevice: any ProvidesDepth,
                backgroundsDirectory: URL = EffectsController.defaultBackgroundsDirectory) {
        self.store = store
        self.target = target
        self.depthDevice = depthDevice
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
        depthDevice.depthEnabled = requirements.contains(.depth)
        let background = configuration.settings.effectiveBackground.rawValue
        Self.log.notice("effects \(background, privacy: .public), requirements \(requirements.rawValue)")
    }
}
