import Foundation

/// Настройки чистки звука из окна «Звук». Хранятся в `AudioSettingsStore` (JSON), новые поля читаются
/// со значениями по умолчанию, поэтому старые сохранения не ломаются.
public struct AudioProcessingSettings: Codable, Equatable, Sendable {
    /// Эхоподавление по звуку из динамиков Mac (нужна опора: запись системного звука, macOS 14.2+).
    public var echoCancellation = true
    /// Шумоподавление RNNoise на любом источнике.
    public var noiseSuppression = true
    /// Сила шумоподавления 0…1: доля обработанного сигнала в смеси с исходным.
    public var suppressionStrength = 1.0
    /// Автоусиление с ограничителем: тихий источник (Kinect −55 dBFS) поднимается до нормы речи.
    public var autoGain = true
    /// Куда автоусиление ведёт речь, dBFS (RMS).
    public var targetLevelDB = -20.0
    /// Луч массива микрофонов (Kinect): прямо, на звук, за мной или выключен.
    public var beamMode = BeamMode.straight
    /// Ширина луча 0…1: 0 — узкий, 1 — как без луча.
    public var beamWidth = 0.0
    /// Смена голоса: включена ли, её параметры и пресет, из которого они взяты (nil — свои ползунки).
    public var voiceEnabled = false
    public var voice = VoiceParameters.neutral
    public var voicePresetID: String?
    /// Шумовой порог: тише порога — тишина.
    public var noiseGate = false
    public var gateThresholdDB = -50.0

    public init() {}

    /// Без обработки: звук как есть (тесты пути и сравнение «до/после»).
    public static var off: AudioProcessingSettings {
        var settings = AudioProcessingSettings()
        settings.echoCancellation = false
        settings.beamMode = .off
        settings.voiceEnabled = false
        settings.noiseSuppression = false
        settings.autoGain = false
        settings.noiseGate = false
        return settings
    }

    enum CodingKeys: String, CodingKey {
        case echoCancellation, noiseSuppression, suppressionStrength, autoGain, targetLevelDB, beamMode, beamWidth
        case voiceEnabled, voice, voicePresetID, noiseGate, gateThresholdDB
    }

    /// Сохранение версии до пресетов: `voiceEffect` («pitch», «anonymous», «robot», «hall») и `pitchSemitones`.
    private enum LegacyKeys: String, CodingKey {
        case voiceEffect, pitchSemitones
    }

    private mutating func decodeLegacyVoice(from decoder: Decoder) throws {
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        guard let effect = try legacy.decodeIfPresent(String.self, forKey: .voiceEffect), effect != "off",
              (try? decoder.container(keyedBy: CodingKeys.self).contains(.voice)) != true
        else {
            return
        }
        voiceEnabled = true
        switch effect {
        case "pitch":
            voice.pitch = try legacy.decodeIfPresent(Double.self, forKey: .pitchSemitones) ?? 0
            voice.formant = voice.pitch
        case "anonymous":
            apply(.anonymous)
        case "robot":
            apply(.robot)
        default:
            apply(.echoHall)
        }
    }

    /// Взять параметры пресета.
    public mutating func apply(_ preset: VoicePreset) {
        voice = preset.parameters
        voicePresetID = preset.id
        voiceEnabled = true
    }

    public static let targetLevelRange: ClosedRange<Double> = -30 ... -12
    public static let gateThresholdRange: ClosedRange<Double> = -70 ... -30

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AudioProcessingSettings()
        echoCancellation = try container.decodeIfPresent(Bool.self, forKey: .echoCancellation) ?? defaults.echoCancellation
        noiseSuppression = try container.decodeIfPresent(Bool.self, forKey: .noiseSuppression) ?? defaults.noiseSuppression
        suppressionStrength = try container.decodeIfPresent(Double.self, forKey: .suppressionStrength)
            ?? defaults.suppressionStrength
        autoGain = try container.decodeIfPresent(Bool.self, forKey: .autoGain) ?? defaults.autoGain
        targetLevelDB = try container.decodeIfPresent(Double.self, forKey: .targetLevelDB) ?? defaults.targetLevelDB
        beamMode = try container.decodeIfPresent(BeamMode.self, forKey: .beamMode) ?? defaults.beamMode
        beamWidth = try container.decodeIfPresent(Double.self, forKey: .beamWidth) ?? defaults.beamWidth
        voiceEnabled = try container.decodeIfPresent(Bool.self, forKey: .voiceEnabled) ?? defaults.voiceEnabled
        voice = try container.decodeIfPresent(VoiceParameters.self, forKey: .voice) ?? defaults.voice
        voicePresetID = try container.decodeIfPresent(String.self, forKey: .voicePresetID)
        try decodeLegacyVoice(from: decoder)
        noiseGate = try container.decodeIfPresent(Bool.self, forKey: .noiseGate) ?? defaults.noiseGate
        gateThresholdDB = try container.decodeIfPresent(Double.self, forKey: .gateThresholdDB) ?? defaults.gateThresholdDB
    }
}
