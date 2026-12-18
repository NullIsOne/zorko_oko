import Foundation
import ZorkoCore
import ZvonkoInput
import ZvonkoOutput
import ZvonkoProcessing

/// Сборка звуковой части: источник → конвейер → виртуальный микрофон «Zvonko Microphone». Без видео, Vision
/// и Core Image, поэтому её подключают и Zorko Oko, и будущее приложение Zvonko только со звуком.
/// Зависимости приходят через `init`, в тестах вместо микрофонов — фейки.
@MainActor
public final class AudioContainer {
    public let settings: AudioSettingsStore
    public let permission: MicrophonePermission
    public let sources: AudioSourceManager
    public let controller: AudioController
    public let output: AudioOutputController
    public let installer: MicPlugInInstaller
    /// Пресеты голоса: встроенные и свои.
    public let voicePresets: VoicePresetLibrary
    /// Системная громкость открытого микрофона (ползунок и подсказка в окне «Звук»).
    public let microphoneVolume: MicrophoneVolumeController
    /// Опора эхоподавления: запись системного звука.
    public let echoReference: EchoReferenceController
    /// «Проверить звук»: запись того, что слышит звонок, и проигрывание в колонки.
    public let soundCheck: SoundCheck

    /// `makeSink`, `deviceExists` и `installer` подменяются в тестах: без них идёт настоящий Core Audio.
    public init(settings: AudioSettingsStore,
                permission: MicrophonePermission,
                devices: any AudioDeviceProviding,
                makeSystemSource: @escaping (String?) -> any AudioSource,
                makeKinectSource: (() -> any AudioSource)? = nil,
                makeSink: @escaping () -> any AudioSink = { DeviceAudioSink.zvonkoMicrophone() },
                deviceExists: @escaping (String) -> Bool = { AudioHAL.deviceID(forUID: $0) != nil },
                installer: MicPlugInInstaller? = nil,
                inputVolume: any InputVolumeProviding = SystemInputVolume(),
                makeEchoReference: (() -> any EchoReferenceSource)? = EchoReferenceController.liveSourceFactory,
                soundCheckPlayer: any SoundCheckPlaying = SoundCheckPlayer()) {
        let controller = AudioController(processor: AudioProcessor(pipeline: AudioPipeline(settings: settings.processing)))
        self.settings = settings
        self.permission = permission
        self.controller = controller
        self.sources = AudioSourceManager(settings: settings, output: controller.processor, devices: devices,
                                          makeSystemSource: makeSystemSource, makeKinectSource: makeKinectSource)
        self.output = AudioOutputController(pipeline: controller.processor.pipeline,
                                            makeSink: makeSink, deviceExists: deviceExists)
        self.installer = installer ?? MicPlugInInstaller(
            deviceExists: { deviceExists(ZvonkoIdentity.microphoneUID) }
        )
        let echoReference = EchoReferenceController(pipeline: controller.processor.pipeline, makeSource: makeEchoReference)
        self.echoReference = echoReference
        controller.onProcessingChange = { processing in
            settings.processing = processing
            echoReference.setEnabled(processing.echoCancellation)
        }
        self.voicePresets = VoicePresetLibrary(settings: settings)
        self.soundCheck = SoundCheck(pipeline: controller.processor.pipeline, player: soundCheckPlayer)
        let microphoneVolume = MicrophoneVolumeController(provider: inputVolume)
        self.microphoneVolume = microphoneVolume
        sources.onInputFormatChange = { format in
            microphoneVolume.track(deviceUID: format?.deviceUID)
        }
    }

    /// Настоящие микрофоны macOS.
    /// `makeKinectSource` — микрофоны Kinect (ZvonkoInputKinect поверх общего с картинкой `KinectConnection`).
    public static func live(settings: AudioSettingsStore, permission: MicrophonePermission,
                            makeKinectSource: (() -> any AudioSource)? = nil) -> AudioContainer {
        let devices = SystemAudioDevices()
        return AudioContainer(settings: settings, permission: permission, devices: devices,
                              makeSystemSource: { SystemMicSource(deviceUID: $0, devices: devices) },
                              makeKinectSource: makeKinectSource)
    }

    public func start() {
        output.start()
        sources.start()
        echoReference.setEnabled(controller.processing.echoCancellation)
    }

    public func shutdown() {
        soundCheck.cancel()
        echoReference.stop()
        sources.shutdown()
        output.shutdown()
    }
}
