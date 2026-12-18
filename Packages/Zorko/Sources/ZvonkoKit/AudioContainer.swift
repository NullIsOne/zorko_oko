import Foundation
import ZvonkoInput

/// Сборка звуковой части: источник → конвейер → (с шага 2) виртуальный микрофон. Без видео, Vision
/// и Core Image, поэтому её подключают и Zorko Oko, и будущее приложение Zvonko только со звуком.
/// Зависимости приходят через `init`, в тестах вместо микрофонов — фейки.
@MainActor
public final class AudioContainer {
    public let settings: AudioSettingsStore
    public let permission: MicrophonePermission
    public let sources: AudioSourceManager
    public let controller: AudioController

    public init(settings: AudioSettingsStore,
                permission: MicrophonePermission,
                devices: any AudioDeviceProviding,
                makeSystemSource: @escaping (String?) -> any AudioSource,
                makeKinectSource: (() -> any AudioSource)? = nil) {
        let controller = AudioController()
        self.settings = settings
        self.permission = permission
        self.controller = controller
        self.sources = AudioSourceManager(settings: settings, output: controller.processor, devices: devices,
                                          makeSystemSource: makeSystemSource, makeKinectSource: makeKinectSource)
    }

    /// Настоящие микрофоны macOS.
    public static func live(settings: AudioSettingsStore, permission: MicrophonePermission) -> AudioContainer {
        let devices = SystemAudioDevices()
        return AudioContainer(settings: settings, permission: permission, devices: devices,
                              makeSystemSource: { SystemMicSource(deviceUID: $0, devices: devices) })
    }

    public func start() {
        sources.start()
    }

    public func shutdown() {
        sources.shutdown()
    }
}
