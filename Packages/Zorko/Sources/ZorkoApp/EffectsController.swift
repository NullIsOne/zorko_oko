import Foundation
import Observation
import os
import ZorkoEffects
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
    /// Как часто писать в журнал текущую яркость кадра (для проверок владельца).
    nonisolated static let brightnessLogInterval: TimeInterval = 5

    public var settings: EffectSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.effects = settings
            apply()
            if settings.nightMode != oldValue.nightMode {
                Self.nightLog.notice("night mode \(self.settings.nightMode ? "on" : "off", privacy: .public)")
                if settings.nightMode {
                    execute(night.nightTurnedOn(now: ProcessInfo.processInfo.systemUptime))
                }
                onNightModeChange?(settings.nightMode)
            }
        }
    }

    public private(set) var configuration = EffectsConfiguration()
    /// Включена автоматика «Скоро вернусь»: на Kinect нужна глубина для порога расстояния детектора
    /// присутствия, даже если эффектам она не нужна (решение владельца, около +3 % ядра).
    public var presenceNeedsDepth = false {
        didSet {
            if presenceNeedsDepth != oldValue {
                apply()
            }
        }
    }
    /// Включена осанка: на Kinect расстояние до головы — по глубине.
    public var postureNeedsDepth = false {
        didSet {
            if postureNeedsDepth != oldValue {
                apply()
            }
        }
    }
    /// Снимается кадр для превью эффекта или «Кадра-образца»: на Kinect нужна глубина.
    public var captureNeedsDepth = false {
        didSet {
            if captureNeedsDepth != oldValue {
                apply()
            }
        }
    }
    /// Включённые свои эффекты по порядку (из `EffectLibrary`).
    public var customEffects = CustomEffectChain() {
        didSet {
            if customEffects != oldValue {
                configuration.customEffects = customEffects
                apply()
            }
        }
    }
    /// Включены жесты: нужны руки и плечи (Vision), а на Kinect — глубина для активной зоны.
    public var gesturesNeedHands = false {
        didSet {
            if gesturesNeedHands != oldValue {
                configuration.wantsHands = gesturesNeedHands
                apply()
            }
        }
    }
    /// Темно, а ночной режим выключен: показываем «Темно — включить ночной режим?».
    public private(set) var darkHint = false

    /// Ночной режим включили или выключили: Kinect переходит в ИК или обратно в цвет.
    @ObservationIgnored public var onNightModeChange: ((Bool) -> Void)?

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let target: any EffectsTarget
    @ObservationIgnored private let kinect: any HasInfraredProjector & ProvidesDepth & SamplesColorBrightness
    @ObservationIgnored private let backgroundsDirectory: URL
    @ObservationIgnored private var night = NightAutomation()
    @ObservationIgnored private var lastBrightnessLogAt: TimeInterval = -.infinity
    @ObservationIgnored private var nightTimer: Timer?
    @ObservationIgnored private var loggedTransition: NightAutomation.Transition?

    /// `backgroundsDirectory` — куда копируется своя картинка фона (Application Support).
    public init(store: SettingsStore, target: any EffectsTarget,
                kinect: any HasInfraredProjector & ProvidesDepth & SamplesColorBrightness,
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
        execute(night.contextChanged(nightContext))
    }

    /// Раз в секунду проверять, не пора ли мерить яркость цветом в ночном режиме (вызывает `AppContainer`).
    public func startNightMonitor() {
        guard nightTimer == nil else {
            return
        }
        nightTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkNight()
            }
        }
    }

    public func stopNightMonitor() {
        nightTimer?.invalidate()
        nightTimer = nil
    }

    /// Проход проверки ночного режима; `now` подменяется в тестах.
    public func checkNight(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        execute(night.tick(context: nightContext, now: now))
    }

    /// Результат замера яркости цветом (с потока Kinect уже на главном).
    public func colorSampled(_ brightness: Double?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let text = brightness.map { String(format: "%.2f", $0) } ?? "failed"
        Self.nightLog.notice("color sample \(text, privacy: .public), bright >= \(NightAutomation.brightThreshold)")
        execute(night.colorSample(brightness, context: nightContext, now: now))
    }

    /// Средняя яркость цветного кадра (из конвейера, ~2 раза в секунду). Темно дольше трёх секунд с Kinect
    /// в цвете — подсказка, а с автопереключением — сразу ночной режим (см. `NightAutomation`).
    public func brightnessChanged(_ brightness: Double, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if now - lastBrightnessLogAt >= Self.brightnessLogInterval {
            lastBrightnessLogAt = now
            Self.nightLog.notice("""
            brightness \(brightness, format: .fixed(precision: 2)) (dark < \(NightAutomation.darkThreshold), \
            bright >= \(NightAutomation.brightThreshold))
            """)
        }
        execute(night.colorBrightness(brightness, context: nightContext, now: now))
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

extension EffectsController: EffectSwitching {
    /// Следующий эффект фона по кругу (жестом): выкл → размытие → замена → удаление → выкл.
    public func nextEffect() {
        let all = EffectSettings.Background.allCases
        let index = all.firstIndex(of: settings.background) ?? 0
        settings.background = all[(index + 1) % all.count]
    }
}

// MARK: - Private

private extension EffectsController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "effects")
    nonisolated static let nightLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "night")

    var nightContext: NightAutomation.Context {
        NightAutomation.Context(autoSwitch: settings.nightAutoSwitch, nightMode: settings.nightMode,
                                isKinect: configuration.sourceHasDepth, isInfrared: configuration.isInfrared)
    }

    /// Команды автоматики ночного режима и запись переходов в журнал.
    func execute(_ commands: [NightAutomation.Command]) {
        if let transition = night.lastTransition, transition != loggedTransition {
            Self.nightLog.notice("transition \(String(describing: transition), privacy: .public)")
        }
        loggedTransition = night.lastTransition
        for command in commands {
            Self.nightLog.notice("command \(String(describing: command), privacy: .public)")
            switch command {
            case .showDarkHint:
                darkHint = true
            case .hideDarkHint:
                darkHint = false
            case .turnNightOn:
                settings.nightMode = true
            case .turnNightOff:
                settings.nightMode = false
            case .sampleColor:
                kinect.sampleColorBrightness { [weak self] brightness in
                    Task { @MainActor in
                        self?.colorSampled(brightness)
                    }
                }
            }
        }
        darkHint = night.darkHint
    }

    func apply() {
        configuration.settings = settings
        target.effectsConfiguration = configuration
        let requirements = configuration.requirements
        // Жесты включены — глубина Kinect нужна зоне и когда он источник, и когда он датчик жестов при вебке.
        kinect.depthEnabled = requirements.contains(.depth) || gesturesNeedHands
            || ((presenceNeedsDepth || postureNeedsDepth || captureNeedsDepth) && configuration.sourceHasDepth)
        if let brightness = settings.irBrightness {
            kinect.irBrightness = brightness
        }
        let background = configuration.settings.effectiveBackground.rawValue
        let custom = configuration.customEffects.active(available: configuration.availableCapabilities).count
        Self.log.notice("effects \(background, privacy: .public), custom \(custom), requirements \(requirements.rawValue)")
    }
}
