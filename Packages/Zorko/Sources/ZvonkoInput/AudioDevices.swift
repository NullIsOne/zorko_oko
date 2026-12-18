import CoreAudio
import Foundation
import os
import ZorkoCore

/// Микрофон macOS в списке источников звука. `id` — UID устройства Core Audio, он же `uniqueID` у AVFoundation.
public struct AudioDeviceInfo: Sendable, Hashable, Identifiable {
    /// Что это за устройство с точки зрения списка микрофонов.
    public enum Kind: Sendable, Hashable {
        /// Настоящий микрофон: встроенный, USB, Bluetooth, вебка.
        case hardware
        /// Виртуальное устройство другого приложения (ZoomAudioDevice, Teams) или агрегат из «Настройки Audio-MIDI».
        /// По умолчанию в списке не показываем.
        case virtual
        /// Служебное устройство Core Audio: приватный агрегат (`CADefaultDeviceAggregate-<pid>-N` — его создаёт
        /// AVAudioEngine в чьём-то процессе), скрытое устройство. Никогда не показываем и не открываем.
        case systemPrivate
    }

    public let id: String
    public let name: String
    public let manufacturer: String
    public let inputChannels: Int
    public let kind: Kind

    public init(id: String, name: String, manufacturer: String = "", inputChannels: Int = 1, kind: Kind = .hardware) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.inputChannels = inputChannels
        self.kind = kind
    }
}

/// Список микрофонов и его изменения. В приложении — Core Audio (`SystemAudioDevices`), в тестах — фейк.
public protocol AudioDeviceProviding: AnyObject, Sendable {
    /// Устройства со входом, которые можно открыть: без наших, без служебных, с виртуальными других приложений
    /// (`AudioDeviceFilter.usable`). Что из них показать в списке, решает `AudioDeviceFilter.listed`.
    func available() -> [AudioDeviceInfo]
    /// UID системного микрофона по умолчанию (может оказаться нашим виртуальным).
    func defaultInputUID() -> String?
    /// Подписка на подключение и отключение устройств и смену микрофона по умолчанию. Колбэк — на главном
    /// потоке. Подписка живёт, пока жив возвращённый объект.
    func observeChanges(_ onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject
}

/// Какие устройства годятся в источники звука и какие показывать в списке.
///
/// Наши устройства не берём никогда, иначе звук пойдёт по кругу: «Zvonko Microphone» и его скрытый вход.
/// Служебные устройства Core Audio тоже никогда.
/// Виртуальные устройства других приложений открыть можно, но в списке они только по переключателю.
public enum AudioDeviceFilter {
    /// Префикс приватных агрегатов, которые AVAudioEngine создаёт для устройства по умолчанию.
    public static let privateAggregatePrefix = "CADefaultDeviceAggregate"

    public static func isOwnOutput(_ device: AudioDeviceInfo) -> Bool {
        device.id.hasPrefix(ZvonkoIdentity.microphoneUID)
            || device.name == ZvonkoIdentity.microphoneName
            || device.name == ZvonkoIdentity.feedName
            || device.manufacturer == ZvonkoIdentity.manufacturer
    }

    public static func isSystemPrivate(_ device: AudioDeviceInfo) -> Bool {
        device.kind == .systemPrivate
            || device.id.hasPrefix(privateAggregatePrefix)
            || device.name.hasPrefix(privateAggregatePrefix)
    }

    /// Можно открыть: есть вход, не наше, не служебное.
    public static func usable(_ devices: [AudioDeviceInfo]) -> [AudioDeviceInfo] {
        devices.filter { $0.inputChannels > 0 && !isOwnOutput($0) && !isSystemPrivate($0) }
    }

    /// Что показать в списке микрофонов: настоящие, а виртуальные других приложений — только по переключателю.
    public static func listed(_ devices: [AudioDeviceInfo], includeVirtual: Bool = false) -> [AudioDeviceInfo] {
        usable(devices).filter { includeVirtual || $0.kind == .hardware }
    }

    /// Какое устройство открыть. `requested` — выбранное пользователем (nil — системное по умолчанию).
    /// По умолчанию берём только настоящий микрофон: если в macOS по умолчанию стоит наш или
    /// виртуальное устройство другого приложения, — первый настоящий.
    /// nil — открыть нечего (выбранное устройство отключено или микрофонов нет).
    public static func resolve(requested: String?, defaultUID: String?, available: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        let candidates = usable(available)
        if let requested {
            return candidates.first { $0.id == requested }
        }
        let hardware = candidates.filter { $0.kind == .hardware }
        if let defaultUID, let device = hardware.first(where: { $0.id == defaultUID }) {
            return device
        }
        return hardware.first
    }
}

/// Микрофоны через Core Audio HAL.
public final class SystemAudioDevices: AudioDeviceProviding, @unchecked Sendable {
    public init() {}

    public func available() -> [AudioDeviceInfo] {
        AudioDeviceFilter.usable(AudioHAL.deviceIDs().compactMap(Self.info))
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
                               inputChannels: channels,
                               kind: kind(deviceID))
    }

    /// По транспорту Core Audio: агрегаты и виртуальные — не настоящие микрофоны, приватные и скрытые — служебные.
    static func kind(_ deviceID: AudioObjectID) -> AudioDeviceInfo.Kind {
        if AudioHAL.uint32(deviceID, kAudioDevicePropertyIsHidden) == 1 {
            return .systemPrivate
        }
        switch AudioHAL.uint32(deviceID, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return AudioHAL.isPrivateAggregate(deviceID) ? .systemPrivate : .virtual
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        default:
            return .hardware
        }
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
