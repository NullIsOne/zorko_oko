import Foundation
import ZorkoCore
import ZorkoInput
import ZorkoProcessing
import ZvonkoKit

/// Настройки приложения поверх `UserDefaults`. Ключи те же, что в 0.1, поэтому выбор пользователя
/// переживает обновление. В тестах — свой `UserDefaults(suiteName:)`.
@MainActor
public final class SettingsStore {
    /// Настройки звука (выбор микрофона, мост) — в том же `UserDefaults`, но своим типом из ZvonkoKit,
    /// чтобы звуковая часть собиралась без картинки.
    public let audio: AudioSettingsStore

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.audio = AudioSettingsStore(defaults: defaults)
    }

    public var selection: SourceSelection {
        get { load(SourceSelection.self, forKey: Keys.selection) ?? .kinect }
        set { save(newValue, forKey: Keys.selection) }
    }

    public var kinectMode: VideoMode {
        get { VideoMode(rawValue: defaults.string(forKey: Keys.kinectMode) ?? "") ?? .color }
        set { defaults.set(newValue.rawValue, forKey: Keys.kinectMode) }
    }

    public var outputFormat: OutputFormat {
        get { OutputFormat(rawValue: defaults.string(forKey: Keys.outputFormat) ?? "") ?? .hd720 }
        set { defaults.set(newValue.rawValue, forKey: Keys.outputFormat) }
    }

    /// Светодиод Kinect мигает красным, пока камеру читает звонок. По умолчанию включён.
    public var recordingIndicator: Bool {
        get { defaults.object(forKey: Keys.recordingIndicator) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.recordingIndicator) }
    }

    /// Настройки окна «Эффекты».
    /// Превью в панели и окне — зеркальное (по умолчанию): рука вправо от себя идёт в превью вправо.
    public var mirrorsPreview: Bool {
        get { defaults.object(forKey: Keys.mirrorsPreview) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.mirrorsPreview) }
    }

    public var effects: EffectSettings {
        get { load(EffectSettings.self, forKey: Keys.effects) ?? EffectSettings() }
        set { save(newValue, forKey: Keys.effects) }
    }

    /// Свои эффекты: порядок и включение.
    public var customEffects: CustomEffectSettings {
        get { load(CustomEffectSettings.self, forKey: Keys.customEffects) ?? CustomEffectSettings() }
        set { save(newValue, forKey: Keys.customEffects) }
    }

    /// Заглушки: «камеры нет» и «Скоро вернусь».
    public var placeholders: PlaceholderSettings {
        get { load(PlaceholderSettings.self, forKey: Keys.placeholders) ?? PlaceholderSettings() }
        set { save(newValue, forKey: Keys.placeholders) }
    }

    /// Жесты в кадре.
    public var gestures: GestureSettings {
        get { load(GestureSettings.self, forKey: Keys.gestures) ?? GestureSettings() }
        set { save(newValue, forKey: Keys.gestures) }
    }

    /// Субтитры в кадре.
    public var subtitles: SubtitleSettings {
        get { load(SubtitleSettings.self, forKey: Keys.subtitles) ?? SubtitleSettings() }
        set { save(newValue, forKey: Keys.subtitles) }
    }

    /// Осанка: напоминания и эталоны по камерам.
    public var posture: PostureSettings {
        get { load(PostureSettings.self, forKey: Keys.posture) ?? PostureSettings() }
        set { save(newValue, forKey: Keys.posture) }
    }
}

// MARK: - Private

private extension SettingsStore {
    enum Keys {
        static let selection = "source.selection"
        static let kinectMode = "kinect.mode"
        static let outputFormat = "output.format"
        static let recordingIndicator = "kinect.recordingIndicator"
        static let mirrorsPreview = "preview.mirrored"
        static let effects = "effects.settings"
        static let customEffects = "effects.custom"
        static let placeholders = "placeholders.settings"
        static let gestures = "gestures.settings"
        static let subtitles = "subtitles.settings"
        static let posture = "posture.settings"
    }

    func save(_ value: some Encodable, forKey key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}
