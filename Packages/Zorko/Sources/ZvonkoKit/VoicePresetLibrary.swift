import Foundation
import Observation
import ZvonkoProcessing

/// Пресеты голоса: встроенные («Робот», «Эхо и зал», «Аноним», «Пискля») и свои. Свои хранятся в настройках
/// (`AudioSettingsStore`, в Zorko Oko — внутри `SettingsStore`); встроенные не удаляются и не переименовываются,
/// но их можно взять за основу и сохранить как свой.
@MainActor @Observable
public final class VoicePresetLibrary {
    public private(set) var custom: [VoicePreset]

    @ObservationIgnored private let settings: AudioSettingsStore

    public init(settings: AudioSettingsStore) {
        self.settings = settings
        custom = settings.customVoicePresets
    }

    public var all: [VoicePreset] { VoicePreset.builtIns + custom }

    public func preset(id: String?) -> VoicePreset? {
        guard let id else {
            return nil
        }
        return all.first { $0.id == id }
    }

    /// Сохранить параметры как новый свой пресет. Пустое имя — «Мой голос N».
    @discardableResult
    public func save(_ parameters: VoiceParameters, name: String) -> VoicePreset {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = VoicePreset(name: trimmed.isEmpty ? "Мой голос \(custom.count + 1)" : trimmed, parameters: parameters)
        custom.append(preset)
        persist()
        return preset
    }

    /// Переписать параметры своего пресета (встроенные не меняются).
    public func update(id: String, parameters: VoiceParameters) {
        guard let index = custom.firstIndex(where: { $0.id == id }) else {
            return
        }
        custom[index].parameters = parameters
        persist()
    }

    public func rename(id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = custom.firstIndex(where: { $0.id == id }) else {
            return
        }
        custom[index].name = trimmed
        persist()
    }

    public func delete(id: String) {
        custom.removeAll { $0.id == id }
        persist()
    }
}

// MARK: - Private

private extension VoicePresetLibrary {
    func persist() {
        settings.customVoicePresets = custom
    }
}
