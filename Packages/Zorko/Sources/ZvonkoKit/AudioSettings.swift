import Foundation
import ZvonkoOutput

/// Какой микрофон выбран в панели. Выбирается отдельно от камеры.
public enum AudioSourceSelection: Hashable, Codable, Sendable {
    /// Как камера: камера Kinect — микрофоны Kinect, иначе системный микрофон по умолчанию.
    case followCamera
    /// Системный микрофон по умолчанию (кроме наших виртуальных).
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
        get { load(AudioSourceSelection.self, forKey: Keys.source) ?? .followCamera }
        set { save(newValue, forKey: Keys.source) }
    }
}

// MARK: - Private

private extension AudioSettingsStore {
    enum Keys {
        static let source = "audio.source"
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
