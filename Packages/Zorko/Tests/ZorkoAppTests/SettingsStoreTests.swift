import Foundation
import Testing
import ZorkoApp
import ZorkoCore
import ZorkoInput

@MainActor
@Suite struct SettingsStoreTests {
    @Test func defaults() {
        let settings = SettingsStore(defaults: makeTestDefaults())
        #expect(settings.selection == .kinect)
        #expect(settings.kinectMode == .color)
        #expect(settings.outputFormat == .hd720)
        #expect(settings.recordingIndicator)
    }

    @Test func valuesPersist() {
        let defaults = makeTestDefaults()
        let settings = SettingsStore(defaults: defaults)
        settings.selection = .camera(id: "cam-1")
        settings.kinectMode = .infrared
        settings.outputFormat = .hd1080
        settings.recordingIndicator = false

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.selection == .camera(id: "cam-1"))
        #expect(reloaded.kinectMode == .infrared)
        #expect(reloaded.outputFormat == .hd1080)
        #expect(!reloaded.recordingIndicator)
    }

    /// Ключи 0.1: после обновления выбор пользователя сохраняется.
    @Test func readsKeysFrom01() {
        let defaults = makeTestDefaults()
        defaults.set("infrared", forKey: "kinect.mode")
        defaults.set("1920x1080", forKey: "output.format")
        defaults.set(false, forKey: "kinect.recordingIndicator")
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.kinectMode == .infrared)
        #expect(settings.outputFormat == .hd1080)
        #expect(!settings.recordingIndicator)
    }
}

@MainActor
@Suite struct SettingsSuiteTests {
    /// Замеры идут с отдельным набором настроек: аргумент запуска выбирает свой UserDefaults.
    @Test func suiteArgumentSelectsSeparateDefaults() throws {
        let arguments = makeTestDefaults()
        #expect(AppContainer.settingsDefaults(arguments: arguments) == .standard)
        let suite = "zorko.tests.suite.\(UUID().uuidString)"
        arguments.set(suite, forKey: AppContainer.settingsSuiteArgument)
        let defaults = AppContainer.settingsDefaults(arguments: arguments)
        #expect(defaults != .standard)
        SettingsStore(defaults: defaults).kinectMode = .infrared
        #expect(UserDefaults(suiteName: suite)?.string(forKey: "kinect.mode") == "infrared")
        defaults.removePersistentDomain(forName: suite)
    }
}
