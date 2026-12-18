import AVFoundation
import Foundation
import ZvonkoInput
import ZvonkoKit
import ZvonkoTestSupport

/// Свой UserDefaults на каждый тест, чтобы тесты не трогали настройки приложения и друг друга.
func makeTestDefaults() -> UserDefaults {
    let name = "zorko.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name) ?? .standard
    defaults.removePersistentDomain(forName: name)
    return defaults
}

/// Звуковая часть с фейковыми микрофонами (Kinect-звук включён, чтобы проверять «как камера»).
@MainActor
func makeTestAudio(settings: AudioSettingsStore = AudioSettingsStore(defaults: makeTestDefaults())) -> AudioContainer {
    AudioContainer(settings: settings,
                   permission: MicrophonePermission { .authorized },
                   devices: FakeAudioDevices([AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone")]),
                   makeSystemSource: { FakeAudioSource(label: $0) },
                   makeKinectSource: { FakeAudioSource(label: "kinect") },
                   makeSink: { FakeAudioSink() },
                   deviceExists: { _ in false },
                   installer: MicPlugInInstaller(bundledURL: nil, installDirectory: URL(fileURLWithPath: "/nonexistent-zorko-tests"),
                                                 deviceExists: { false }, runPrivileged: { _ in }),
                   inputVolume: FakeInputVolume(),
                   makeEchoReference: nil)
}
