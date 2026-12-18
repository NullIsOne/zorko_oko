import Foundation
import Testing
import ZvonkoProcessing
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Свои пресеты голоса: сохранение, загрузка, переименование, удаление; «Изменён» и «Сохранить как…» в окне «Звук».
@MainActor
@Suite struct VoicePresetTests {
    /// Сохранённый пресет переживает перезапуск: новая библиотека на тех же настройках его видит.
    @Test func savedPresetLoadsBack() {
        let defaults = makeAudioTestDefaults()
        let library = VoicePresetLibrary(settings: AudioSettingsStore(defaults: defaults))
        var parameters = VoicePreset.squeaky.parameters
        parameters.echoMix = 0.2
        let saved = library.save(parameters, name: "  Мышка ")
        #expect(saved.name == "Мышка" && !saved.isBuiltIn)

        let reloaded = VoicePresetLibrary(settings: AudioSettingsStore(defaults: defaults))
        #expect(reloaded.custom == [saved])
        #expect(reloaded.preset(id: saved.id)?.parameters == parameters)
        #expect(reloaded.all.count == VoicePreset.builtIns.count + 1)
    }

    @Test func renameUpdateDelete() {
        let defaults = makeAudioTestDefaults()
        let library = VoicePresetLibrary(settings: AudioSettingsStore(defaults: defaults))
        let saved = library.save(.neutral, name: "")
        #expect(saved.name == "Мой голос 1")

        library.rename(id: saved.id, to: "Бас")
        library.rename(id: saved.id, to: "   ")
        var deeper = VoiceParameters.neutral
        deeper.pitch = -6
        library.update(id: saved.id, parameters: deeper)
        let reloaded = VoicePresetLibrary(settings: AudioSettingsStore(defaults: defaults))
        #expect(reloaded.custom.first?.name == "Бас")
        #expect(reloaded.custom.first?.parameters.pitch == -6)

        reloaded.delete(id: saved.id)
        #expect(VoicePresetLibrary(settings: AudioSettingsStore(defaults: defaults)).custom.isEmpty)
    }

    /// Встроенные не удаляются, не переименовываются и не переписываются.
    @Test func builtInsStay() {
        let library = VoicePresetLibrary(settings: AudioSettingsStore(defaults: makeAudioTestDefaults()))
        library.delete(id: VoicePreset.robot.id)
        library.rename(id: VoicePreset.robot.id, to: "Не робот")
        library.update(id: VoicePreset.robot.id, parameters: .neutral)
        #expect(library.preset(id: VoicePreset.robot.id) == VoicePreset.robot)
    }

    /// Встроенный сдвинули — «Изменён»; «Сохранить как…» делает свой пресет на его основе и выбирает его.
    @Test func modifiedBuiltInSavesAsCustom() {
        let fixture = AudioFixture()
        let model = AudioViewModel(audio: fixture.audio)
        model.voiceSelection = VoicePreset.squeaky.id
        #expect(model.voiceEnabled && !model.isVoiceModified && !model.canEditSelectedPreset)

        model.voice.hallMix = 0.4
        #expect(model.isVoiceModified)

        model.saveVoicePreset(named: "Пискля в зале")
        #expect(!model.isVoiceModified && model.canEditSelectedPreset)
        #expect(model.selectedVoicePreset?.parameters.hallMix == 0.4)
        #expect(model.selectedVoicePreset?.parameters.pitch == VoicePreset.squeaky.parameters.pitch)
        #expect(fixture.settings.customVoicePresets.map(\.name) == ["Пискля в зале"])
        #expect(fixture.settings.processing.voicePresetID == model.selectedVoicePreset?.id)

        model.deleteSelectedPreset()
        #expect(fixture.settings.customVoicePresets.isEmpty)
        #expect(model.voiceSelection == AudioViewModel.voiceCustom)

        model.voiceSelection = AudioViewModel.voiceOff
        #expect(!fixture.settings.processing.voiceEnabled)
    }
}
