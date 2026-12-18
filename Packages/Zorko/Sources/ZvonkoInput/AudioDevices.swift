import CoreAudio
import Foundation
import os
import ZorkoCore

/// Микрофон macOS в списке источников звука. `id` — UID устройства Core Audio, он же `uniqueID` у AVFoundation.
public struct AudioDeviceInfo: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let manufacturer: String
    public let inputChannels: Int

    public init(id: String, name: String, manufacturer: String = "", inputChannels: Int = 1) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.inputChannels = inputChannels
    }
}

/// Список микрофонов и его изменения. В приложении — Core Audio (`SystemAudioDevices`), в тестах — фейк.
public protocol AudioDeviceProviding: AnyObject, Sendable {
    /// Устройства со входом, без наших виртуальных (см. `AudioDeviceFilter`).
    func available() -> [AudioDeviceInfo]
    /// UID системного микрофона по умолчанию (может оказаться нашим виртуальным).
    func defaultInputUID() -> String?
    /// Подписка на подключение и отключение устройств и смену микрофона по умолчанию. Колбэк — на главном
    /// потоке. Подписка живёт, пока жив возвращённый объект.
    func observeChanges(_ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject
}

/// Наши виртуальные устройства в источники не берём, иначе звук пойдёт по кругу: «Zvonko Microphone»
/// и его скрытый вход.
public enum AudioDeviceFilter {
    public static func isOwnOutput(_ device: AudioDeviceInfo) -> Bool {
        device.id.hasPrefix(ZvonkoIdentity.microphoneUID)
            || device.name == ZvonkoIdentity.microphoneName
            || device.name == ZvonkoIdentity.feedName
            || device.manufacturer == ZvonkoIdentity.manufacturer
    }

    public static func filtered(_ devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.filter { $0.inputChannels > 0 && !isOwnOutput($0) }
    }

    /// Какое устройство открыть. `requested` — выбранное пользователем (nil — системное по умолчанию).
    /// Если по умолчанию в системе стоит наш же виртуальный микрофон, берём первый настоящий.
    /// nil — открыть нечего (выбранное устройство отключено или микрофонов нет).
    public static func resolve(requested: String?, defaultUID: String?, available: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        if let requested {
            return available.first { $0.id == requested }
        }
        if let defaultUID, let device = available.first(where: { $0.id == defaultUID }) {
            return device
        }
        return available.first
    }
}

/// Микрофоны через Core Audio HAL.
public final class SystemAudioDevices: AudioDeviceProviding, @unchecked Sendable {
    public init() {}

    public func available() -> [AudioDeviceInfo] {
        AudioDeviceFilter.filtered(AudioHAL.deviceIDs().compactMap(Self.info))
    }

    public func defaultInputUID() -> String? {
        AudioHAL.defaultInputDeviceID().flatMap(AudioHAL.uid)
    }

    public func observeChanges(_ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject {
        AudioDeviceObservation(onChange: onChange)
    }

    /// ID устройства Core Audio по UID (для AVAudioEngine).
    public static func deviceID(forUID uid: String) -> AudioObjectID? {
        AudioHAL.deviceID(forUID: uid)
    }
}

// MARK: - Private

private extension SystemAudioDevices {
    static func info(_ deviceID: AudioObjectID) -> AudioDeviceInfo? {
        let channels = AudioHAL.channels(deviceID, scope: kAudioObjectPropertyScopeInput)
        guard channels > 0, let uid = AudioHAL.uid(deviceID) else {
            return nil
        }
        return AudioDeviceInfo(id: uid,
                               name: AudioHAL.name(deviceID) ?? uid,
                               manufacturer: AudioHAL.string(deviceID, kAudioObjectPropertyManufacturer) ?? "",
                               inputChannels: channels)
    }
}

/// Слушатели Core Audio на список устройств и микрофон по умолчанию; снимаются в `deinit`.
private final class AudioDeviceObservation: @unchecked Sendable {
    private let listener: AudioObjectPropertyListenerBlock
    private let selectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
    ]

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        listener = { _, _ in
            Task { @MainActor in onChange() }
        }
        for selector in selectors {
            var address = AudioHAL.address(selector)
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                             DispatchQueue.main, listener)
            if status != noErr {
                Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")
                    .error("device listener \(selector) failed: \(status)")
            }
        }
    }

    deinit {
        for selector in selectors {
            var address = AudioHAL.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                   DispatchQueue.main, listener)
        }
    }
}
