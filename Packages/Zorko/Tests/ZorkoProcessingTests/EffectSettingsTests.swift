import Foundation
import Testing
@testable import ZorkoProcessing

@Suite struct EffectSettingsTests {
    @Test func requirementsFollowEffectAndSource() {
        var settings = EffectSettings()
        #expect(EffectsConfiguration(settings: settings, sourceHasDepth: true).requirements.isEmpty)
        #expect(EffectsConfiguration(settings: settings).requirements.isEmpty)

        settings.background = .blur
        #expect(EffectsConfiguration(settings: settings, sourceHasDepth: true).requirements == [.depth, .personMask])
        #expect(EffectsConfiguration(settings: settings, sourceHasDepth: true, isInfrared: true).requirements == [.depth])
        #expect(EffectsConfiguration(settings: settings).requirements == [.personMask])

        settings.invisibleWall = true
        #expect(EffectsConfiguration(settings: settings).requirements == [.personMask, .largestPersonOnly])
        #expect(EffectsConfiguration(settings: settings, sourceHasDepth: true).requirements == [.depth, .personMask])
    }

    /// Стена без эффекта фона прячет всё за границей сплошным цветом.
    @Test func wallAloneRemovesBackground() {
        var settings = EffectSettings()
        settings.invisibleWall = true
        #expect(settings.effectiveBackground == .remove)
        #expect(EffectsConfiguration(settings: settings, sourceHasDepth: true).requirements == [.depth, .personMask])
    }

    /// Настройки из более ранней версии (без части полей) читаются с умолчаниями.
    @Test func decodesPartialJSON() throws {
        let json = Data(#"{"background":"blur","depthThreshold":90}"#.utf8)
        let settings = try JSONDecoder().decode(EffectSettings.self, from: json)
        #expect(settings.background == .blur)
        #expect(settings.depthThreshold == 90)
        #expect(settings.blurStrength == EffectSettings().blurStrength)
        #expect(!settings.invisibleWall)
    }

    @Test func roundTrip() throws {
        var settings = EffectSettings()
        settings.background = .replace
        settings.replacement = .file(path: "/tmp/bg.png")
        settings.removeColor = .init(red: 0, green: 1, blue: 0)
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(EffectSettings.self, from: data) == settings)
    }
}
