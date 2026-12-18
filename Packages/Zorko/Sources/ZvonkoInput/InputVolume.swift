import CoreAudio
import Foundation
import os
import ZorkoCore

/// Системная громкость входа микрофона («Входной уровень» в Системных настройках). Её меняют и другие приложения:
/// Zoom с автоподстройкой ставит, например, гарнитуру на треть, и мы получаем уже ослабленный звук.
/// В приложении — Core Audio (`SystemInputVolume`), в тестах — фейк.
public protocol InputVolumeProviding: AnyObject, Sendable {
    /// 0…1; nil — устройство громкость входа не даёт.
    func inputVolume(deviceUID: String) -> Float?
    func canSetInputVolume(deviceUID: String) -> Bool
    func setInputVolume(_ volume: Float, deviceUID: String)
    /// Подписка на изменения громкости (их делают и другие приложения); колбэк на главном потоке.
    /// Подписка живёт, пока жив возвращённый объект.
    func observeInputVolume(deviceUID: String, _ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject?
}

public final class SystemInputVolume: InputVolumeProviding, @unchecked Sendable {
    public init() {}

    public func inputVolume(deviceUID: String) -> Float? {
        AudioHAL.deviceID(forUID: deviceUID).flatMap(AudioHAL.inputVolume)
    }

    public func canSetInputVolume(deviceUID: String) -> Bool {
        AudioHAL.deviceID(forUID: deviceUID).map(AudioHAL.canSetInputVolume) ?? false
    }

    public func setInputVolume(_ volume: Float, deviceUID: String) {
        if let deviceID = AudioHAL.deviceID(forUID: deviceUID) {
            AudioHAL.setInputVolume(deviceID, volume)
        }
    }

    public func observeInputVolume(deviceUID: String, _ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject? {
        guard let deviceID = AudioHAL.deviceID(forUID: deviceUID) else {
            return nil
        }
        let elements = AudioHAL.inputVolumeElements(deviceID)
        return elements.isEmpty ? nil : InputVolumeObservation(deviceID: deviceID, elements: elements, onChange: onChange)
    }
}

/// Слушатели громкости входа на устройстве; снимаются в `deinit`.
private final class InputVolumeObservation: @unchecked Sendable {
    private let deviceID: AudioObjectID
    private let elements: [AudioObjectPropertyElement]
    private let listener: AudioObjectPropertyListenerBlock

    init(deviceID: AudioObjectID, elements: [AudioObjectPropertyElement], onChange: @escaping @MainActor @Sendable () -> Void) {
        self.deviceID = deviceID
        self.elements = elements
        listener = { _, _ in
            Task { @MainActor in onChange() }
        }
        for element in elements {
            var address = AudioHAL.address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput,
                                           element: element)
            AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, listener)
        }
    }

    deinit {
        for element in elements {
            var address = AudioHAL.address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput,
                                           element: element)
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, listener)
        }
    }
}
