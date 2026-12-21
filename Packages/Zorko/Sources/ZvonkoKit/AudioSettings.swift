import Foundation
import ZvonkoOutput
import ZvonkoProcessing

/// Какой микрофон выбран в панели. Звук к камере не привязан: камера — ракурс, а микрофон должен быть рядом
/// с говорящим (гарнитура, вебка, Kinect выбираются явно).
/// Сохранённое значение прежней версии («как камера») не читается и молча становится `systemDefault`.
public enum AudioSourceSelection: Hashable, Codable, Sendable {
    /// Системный микрофон по умолчанию (кроме наших виртуальных) — выбор по умолчанию.
    case systemDefault
    case kinect
    /// Конкретный микрофон по UID Core Audio.
    case device(id: String)
}

/// Настройки звука поверх `UserDefaults`. Отдельно от настроек картинки, чтобы звуковую часть можно было
/// собрать без видео (будущее приложение Zvonko). В Zorko Oko их хранит `SettingsStore` в том же `UserDefaults`.
@MainActor
public final class AudioSettingsStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var source: AudioSourceSelection {
        get { load(AudioSourceSelection.self, forKey: Keys.source) ?? .systemDefault }
        set { save(newValue, forKey: Keys.source) }
    }

    /// Имя выбранного микрофона: чтобы, пока он отключён, писать «<имя> — не подключён».
    public var sourceDeviceName: String? {
        get { defaults.string(forKey: Keys.sourceDeviceName) }
        set { defaults.set(newValue, forKey: Keys.sourceDeviceName) }
    }

    /// Чистка звука: шумоподавление, автоусиление, порог.
    public var processing: AudioProcessingSettings {
        get { load(AudioProcessingSettings.self, forKey: Keys.processing) ?? AudioProcessingSettings() }
        set { save(newValue, forKey: Keys.processing) }
    }

    /// Свои пресеты голоса.
    public var customVoicePresets: [VoicePreset] {
        get { load([VoicePreset].self, forKey: Keys.voicePresets) ?? [] }
        set { save(newValue, forKey: Keys.voicePresets) }
    }

    /// Показывать в списке микрофонов виртуальные устройства других приложений. По умолчанию нет.
    public var showVirtualDevices: Bool {
        get { defaults.bool(forKey: Keys.showVirtualDevices) }
        set { defaults.set(newValue, forKey: Keys.showVirtualDevices) }
    }
}

// MARK: - Private

private extension AudioSettingsStore {
    enum Keys {
        static let source = "audio.source"
        static let showVirtualDevices = "audio.showVirtualDevices"
        static let sourceDeviceName = "audio.sourceDeviceName"
        static let processing = "audio.processing"
        static let voicePresets = "audio.voicePresets"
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
