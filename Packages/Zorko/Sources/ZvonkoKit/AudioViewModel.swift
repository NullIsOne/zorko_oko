import Foundation
import Observation
import ZorkoCore
import ZvonkoInput
import ZvonkoOutput
import ZvonkoProcessing

/// Пункт выбора микрофона.
public struct AudioSourceOption: Hashable, Identifiable, Sendable {
    public let selection: AudioSourceSelection
    public let title: String
    /// Пункт виден, но выбрать его пока нельзя (Kinect до шага 5).
    public let isEnabled: Bool

    public var id: AudioSourceSelection { selection }

    public init(selection: AudioSourceSelection, title: String, isEnabled: Bool = true) {
        self.selection = selection
        self.title = title
        self.isEnabled = isEnabled
    }
}

/// Модель окна «Звук» и строки микрофона в панели: выбор источника, уровень, состояние, разрешение.
/// Зависимости через `init`, без SwiftUI — её же возьмёт приложение Zvonko.
@MainActor @Observable
public final class AudioViewModel {
    public static let deniedHint = "Микрофонам Mac нужно разрешение «Микрофон»"

    @ObservationIgnored private let audio: AudioContainer

    public init(audio: AudioContainer) {
        self.audio = audio
    }

    public var selection: AudioSourceSelection {
        get { audio.sources.selection }
        set { audio.sources.selection = newValue }
    }

    public static let kinectPendingTitle = "\(AudioSourceManager.kinectTitle) — появится в шаге 5"

    /// «По умолчанию в macOS», Kinect (до шага 5 — серый), микрофоны Mac под их системными именами,
    /// выбранный, но скрытый или отключённый.
    public var options: [AudioSourceOption] {
        let sources = audio.sources
        var options = [AudioSourceOption(selection: .systemDefault, title: "По умолчанию в macOS")]
        options.append(sources.kinectAvailable
            ? AudioSourceOption(selection: .kinect, title: AudioSourceManager.kinectTitle)
            : AudioSourceOption(selection: .kinect, title: Self.kinectPendingTitle, isEnabled: false))
        options += sources.devices.map { AudioSourceOption(selection: .device(id: $0.id), title: $0.name) }
        if let missing = sources.missingDeviceName, case .device(let id) = sources.selection {
            options.append(AudioSourceOption(selection: .device(id: id), title: "\(missing) — не подключён"))
        }
        return options
    }

    /// Переключатель в окне «Звук»: виртуальные устройства других приложений (ZoomAudioDevice, Teams).
    public var showVirtualDevices: Bool {
        get { audio.sources.showVirtualDevices }
        set { audio.sources.showVirtualDevices = newValue }
    }

    public var state: CaptureState { audio.sources.state }
    public var isRunning: Bool { state == .running }
    public var statusText: String { AudioSourceManager.statusText(state) }

    /// Что слушаем на самом деле: для «по умолчанию» — конкретное устройство.
    public var sourceName: String { audio.sources.sourceName }

    /// Выбранный источник недоступен, звук идёт с другого устройства: «<имя> — не подключён, сейчас: …».
    public var substitutionNote: String? { audio.sources.substitutionNote }

    /// «MacBook Pro Microphone · 1 канал · 48 кГц» — что реально приходит.
    public var inputDescription: String {
        guard isRunning, let format = audio.sources.inputFormat else {
            return "—"
        }
        return format.summary
    }

    public var level: AudioLevel { audio.controller.level }
    public var meterValue: Double { isRunning ? level.meterValue : 0 }
    public var isSpeaking: Bool { isRunning && level.isSpeaking }

    /// «−32 dB» для подписи у индикатора.
    public var levelText: String {
        guard isRunning, level.envelopeDB > AudioLevel.floorDB else {
            return "—"
        }
        return String(format: "%.0f dB", level.envelopeDB)
    }

    // MARK: - Чистка звука

    /// Эхоподавление: из микрофона вычитается звук из динамиков Mac (нужна запись системного звука).
    public var echoCancellation: Bool {
        get { audio.controller.processing.echoCancellation }
        set { audio.controller.processing.echoCancellation = newValue }
    }

    public var echoAvailable: Bool { audio.echoReference.state != .unavailable }
    public var echoStatusText: String { audio.echoReference.statusText }

    /// Опора не идёт (нет звука или нет разрешения) — показать кнопку настроек.
    public var echoNeedsAttention: Bool {
        switch audio.echoReference.state {
        case .running(signal: false), .failed: true
        case .running(signal: true), .off, .unavailable: false
        }
    }

    public func openEchoSettings() {
        audio.echoReference.openSettings()
    }

    public var noiseSuppression: Bool {
        get { audio.controller.processing.noiseSuppression }
        set { audio.controller.processing.noiseSuppression = newValue }
    }

    /// Сила шумоподавления 0…1.
    public var suppressionStrength: Double {
        get { audio.controller.processing.suppressionStrength }
        set { audio.controller.processing.suppressionStrength = newValue }
    }

    public var autoGain: Bool {
        get { audio.controller.processing.autoGain }
        set { audio.controller.processing.autoGain = newValue }
    }

    public var targetLevelDB: Double {
        get { audio.controller.processing.targetLevelDB }
        set { audio.controller.processing.targetLevelDB = newValue.rounded() }
    }

    public var targetLevelRange: ClosedRange<Double> { AudioProcessingSettings.targetLevelRange }

    public var noiseGate: Bool {
        get { audio.controller.processing.noiseGate }
        set { audio.controller.processing.noiseGate = newValue }
    }

    public var gateThresholdDB: Double {
        get { audio.controller.processing.gateThresholdDB }
        set { audio.controller.processing.gateThresholdDB = newValue.rounded() }
    }

    public var gateThresholdRange: ClosedRange<Double> { AudioProcessingSettings.gateThresholdRange }

    /// Громкость после обработки — что слышит звонок.
    public var outputLevel: AudioLevel { audio.controller.outputLevel }
    public var outputMeterValue: Double { isRunning ? outputLevel.meterValue : 0 }

    public var outputLevelText: String {
        guard isRunning, outputLevel.envelopeDB > AudioLevel.floorDB else {
            return "—"
        }
        return String(format: "%.0f dB", outputLevel.envelopeDB)
    }

    // MARK: - Смена голоса

    /// Пункт списка «Голос»: выключено, пресет или свои ползунки без пресета.
    /// «Проверить звук».
    public var soundCheck: SoundCheck { audio.soundCheck }

    public static let voiceOff = "off"
    public static let voiceCustom = "custom"

    public var voicePresets: [VoicePreset] { audio.voicePresets.all }

    public var voiceSelection: String {
        get {
            let processing = audio.controller.processing
            guard processing.voiceEnabled else {
                return Self.voiceOff
            }
            return processing.voicePresetID.flatMap { audio.voicePresets.preset(id: $0)?.id } ?? Self.voiceCustom
        }
        set {
            if newValue == Self.voiceOff {
                audio.controller.processing.voiceEnabled = false
            } else if let preset = audio.voicePresets.preset(id: newValue) {
                audio.controller.processing.apply(preset)
            } else {
                audio.controller.processing.voiceEnabled = true
                audio.controller.processing.voicePresetID = nil
            }
        }
    }

    public var voiceEnabled: Bool { audio.controller.processing.voiceEnabled }

    /// Выбранный пресет (если ползунки взяты из него).
    public var selectedVoicePreset: VoicePreset? {
        audio.voicePresets.preset(id: audio.controller.processing.voicePresetID)
    }

    /// Ползунки сдвинуты относительно выбранного пресета — «Изменён» и «Сохранить как…».
    public var isVoiceModified: Bool {
        guard voiceEnabled, let preset = selectedVoicePreset else {
            return false
        }
        return preset.parameters != audio.controller.processing.voice
    }

    /// Свои пресеты можно переименовать, обновить и удалить; встроенные — только взять за основу.
    public var canEditSelectedPreset: Bool { selectedVoicePreset.map { !$0.isBuiltIn } ?? false }

    /// Параметры голоса для ползунков. Сдвиг ползунка включает смену голоса.
    public var voice: VoiceParameters {
        get { audio.controller.processing.voice }
        set {
            audio.controller.processing.voice = newValue
            audio.controller.processing.voiceEnabled = true
        }
    }

    /// «Сохранить как…»: текущие ползунки — новый свой пресет, он же становится выбранным.
    public func saveVoicePreset(named name: String) {
        let preset = audio.voicePresets.save(audio.controller.processing.voice, name: name)
        audio.controller.processing.voicePresetID = preset.id
    }

    /// Переписать выбранный свой пресет текущими ползунками.
    public func updateSelectedPreset() {
        guard canEditSelectedPreset, let id = audio.controller.processing.voicePresetID else {
            return
        }
        audio.voicePresets.update(id: id, parameters: audio.controller.processing.voice)
    }

    public func renameSelectedPreset(to name: String) {
        guard canEditSelectedPreset, let id = audio.controller.processing.voicePresetID else {
            return
        }
        audio.voicePresets.rename(id: id, to: name)
    }

    /// Удалить выбранный свой пресет; ползунки остаются как были.
    public func deleteSelectedPreset() {
        guard canEditSelectedPreset, let id = audio.controller.processing.voicePresetID else {
            return
        }
        audio.voicePresets.delete(id: id)
        audio.controller.processing.voicePresetID = nil
    }

    nonisolated public static func semitoneText(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded == 0 ? "0" : (rounded > 0 ? "+\(rounded)" : "\(rounded)")
    }

    // MARK: - Луч массива микрофонов (Kinect)

    /// Источник — массив микрофонов (4 канала): есть направление и луч.
    public var isMicArray: Bool { isRunning && audio.sources.inputFormat?.channelCount == 4 }

    /// Профиль «дальний микрофон» для Kinect: что он делает и, если луч выключен, совет включить.
    public var farFieldHint: String? {
        guard isMicArray else {
            return nil
        }
        let profile = "Дальний микрофон: гул ниже 90 Гц срезается, тихая речь подтягивается перед шумоподавлением, "
            + "усиление растёт только на речи, порог не работает."
        return beamMode == .off ? profile + " Включите луч «Прямо» или «На звук» — речь станет чище." : profile
    }

    public var beamMode: BeamMode {
        get { audio.controller.processing.beamMode }
        set {
            guard newValue != .followMe || followMeAvailable else {
                return
            }
            audio.controller.processing.beamMode = newValue
        }
    }

    public var beamModes: [BeamMode] { BeamMode.allCases }

    /// «За мной» — только когда есть картинка с положением головы.
    public var followMeAvailable: Bool { audio.controller.headDirection != nil }

    public var beamWidth: Double {
        get { audio.controller.processing.beamWidth }
        set { audio.controller.processing.beamWidth = newValue }
    }

    /// Откуда звук, °; nil — нет массива или оценки.
    public var soundDegrees: Double? { isMicArray ? audio.controller.direction?.degrees : nil }
    /// Видимость точки направления: 1 во время речи, в паузе держится и плавно гаснет.
    public var soundOpacity: Double { audio.controller.direction?.confidence ?? 0 }
    public var beamDegrees: Double? { isMicArray ? audio.controller.beam : nil }

    /// «Звук 20° вправо · луч 15° вправо».
    public var directionText: String {
        guard isMicArray else {
            return "Направление есть только у микрофонов Kinect"
        }
        let sound = soundDegrees.map { "Звук \(Self.describe($0))" } ?? "Звук —"
        let beam = beamDegrees.map { "луч \(Self.describe($0))" } ?? "луч выключен"
        return "\(sound) · \(beam)"
    }

    nonisolated public static func describe(_ degrees: Double) -> String {
        let rounded = Int(degrees.rounded())
        if abs(rounded) < 3 {
            return "прямо"
        }
        return rounded > 0 ? "\(rounded)° вправо" : "\(-rounded)° влево"
    }

    // MARK: - Системная громкость микрофона

    /// Есть ли у открытого микрофона громкость в macOS (у вебок и Kinect её может не быть).
    public var hasSystemVolume: Bool { audio.microphoneVolume.volume != nil }
    public var canChangeSystemVolume: Bool { audio.microphoneVolume.isSettable }

    /// Ползунок «Громкость в macOS»: меняет системную громкость только по действию пользователя.
    public var systemVolume: Double {
        get { Double(audio.microphoneVolume.volume ?? 1) }
        set { audio.microphoneVolume.setVolume(Float(newValue)) }
    }

    public var systemVolumeText: String { "\(Int((systemVolume * 100).rounded()))%" }
    public var systemVolumeHint: String? { audio.microphoneVolume.hint }

    /// Слушаем микрофон Mac, а разрешения нет: показываем, где включить.
    public var permissionBlocksSource: Bool {
        guard case .system = audio.sources.resolved else {
            return false
        }
        return audio.permission.isDenied
    }

    public var permissionStatusText: String { audio.permission.statusText }

    public func openPermissionSettings() {
        audio.permission.request()
    }

    /// Панель или окно открылись: свежий список микрофонов, статус разрешения и плагина.
    public func refresh() {
        audio.sources.refreshDevices()
        audio.permission.refresh()
        audio.installer.refresh()
        audio.microphoneVolume.refresh()
    }

    /// Окно «Звук» открыли или закрыли: направление звука считаем, только пока его видно (или луч идёт «на звук»);
    /// при закрытии останавливаем «Проверить звук».
    public func windowVisibilityChanged(_ isVisible: Bool) {
        audio.controller.processor.pipeline.showsDirection = isVisible
        if !isVisible {
            audio.soundCheck.cancel()
        }
    }

    // MARK: - Вывод в звонок

    public var outputStatus: AudioOutputStatus { audio.output.status }
    public var outputStatusText: String {
        isMuted ? Self.mutedStatus : audio.output.status.text
    }

    /// Строка «Zvonko Microphone» в панели, пока мьют: видно, что в звонок идёт тишина.
    public static let mutedStatus = "микрофон выключен — идёт тишина"

    /// Мьют «Zvonko Microphone» (кнопка в панели и в окне «Звук»).
    public var isMuted: Bool {
        get { audio.controller.isMuted }
        set { audio.controller.isMuted = newValue }
    }

    /// Иконка кнопки мьюта (SF Symbols): микрофон, пока звук идёт, перечёркнутый — в мьюте.
    public var muteSymbol: String { isMuted ? "mic.slash.fill" : "mic.fill" }

    /// Что сделает кнопка мьюта — для VoiceOver и подсказки.
    public var muteActionTitle: String { isMuted ? "Включить микрофон" : "Выключить микрофон" }

    public func toggleMute() {
        audio.controller.toggleMute()
    }
    public var isSending: Bool { audio.output.status.isSending }
    /// Индикатор: «Zvonko Microphone» правда получает звук, не тишину.
    public var outputHasSignal: Bool { audio.output.status.isSending && audio.output.status.hasSignal }
    public var outputStatsText: String { audio.output.statsText }

    /// Какое устройство выбрать в звонке.
    public var callDeviceName: String { AudioOutputStatus.callDeviceName }

    /// Что выбрать в звонке.
    public var callDeviceHint: String { "В звонке выберите микрофон «\(callDeviceName)»" }

    /// Свой плагин не установлен — показываем кнопку установки.
    public var showsInstall: Bool { outputStatus.state == .missing }

    // MARK: - Плагин «Zvonko Microphone»

    public var plugInState: MicPlugInInstaller.State { audio.installer.state }
    public var plugInActivity: MicPlugInInstaller.Activity { audio.installer.activity }
    public var isPlugInBusy: Bool {
        if case .working = plugInActivity {
            return true
        }
        return false
    }

    public var plugInStatusText: String {
        switch plugInActivity {
        case .working(let title):
            return title
        case .failed(let message):
            return "Не получилось: \(message)"
        case .idle:
            break
        }
        switch plugInState {
        case .notBundled:
            return "В этой сборке плагина нет"
        case .notInstalled:
            return "Не установлен"
        case .installed(let version):
            return audio.installer.deviceLoaded
                ? "Установлен, версия \(version)"
                : "Установлен (\(version)), но macOS его не загрузила — перезапустите Mac"
        case .outdated(let installed, let bundled):
            return "Установлена версия \(installed), есть \(bundled)"
        }
    }

    /// «Установить», «Обновить» или nil, если ставить нечего.
    public var plugInInstallTitle: String? {
        switch plugInState {
        case .notInstalled: "Установить…"
        case .outdated: "Обновить…"
        case .notBundled, .installed: nil
        }
    }

    public var canUninstallPlugIn: Bool {
        switch plugInState {
        case .installed, .outdated: true
        case .notBundled, .notInstalled: false
        }
    }

    public func installPlugIn() {
        Task { await audio.installer.install() }
    }

    public func uninstallPlugIn() {
        Task { await audio.installer.uninstall() }
    }
}
