import CoreAudio
import Foundation

/// Чтение свойств Core Audio HAL. Нужно и входу (список микрофонов), и выходу (устройство по UID, слушает ли
/// кто-то микрофон), а модули одного уровня друг от друга не зависят — поэтому здесь.
public enum AudioHAL {
    public static func deviceIDs() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    /// ID устройства по UID. Находит и скрытые устройства (вход «Zvonko Microphone Feed»).
    public static func deviceID(forUID uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var cfUID = uid as CFString
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), qualifier, &size, &deviceID)
        }
        if status == noErr, deviceID != kAudioObjectUnknown {
            return deviceID
        }
        return deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    public static func defaultInputDeviceID() -> AudioObjectID? {
        let id = uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        return id.flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    public static func uid(_ deviceID: AudioObjectID) -> String? {
        string(deviceID, kAudioDevicePropertyDeviceUID)
    }

    public static func name(_ deviceID: AudioObjectID) -> String? {
        string(deviceID, kAudioObjectPropertyName)
    }

    public static func string(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else {
            return nil
        }
        return value.takeRetainedValue() as String
    }

    public static func uint32(_ objectID: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    /// Каналы устройства в одном направлении (`kAudioObjectPropertyScopeInput` или `…Output`).
    public static func channels(_ deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, list) == noErr else {
            return 0
        }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Приватный агрегат (его видно всем, но создан он чужим процессом для себя, например AVAudioEngine).
    public static func isPrivateAggregate(_ deviceID: AudioObjectID) -> Bool {
        var address = address(kAudioAggregateDevicePropertyComposition)
        var value: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let composition = value?.takeRetainedValue() as? [String: Any] else {
            return false
        }
        return (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue ?? false
    }

    // MARK: - Системная громкость входа

    /// Громкость входа устройства 0…1 (как ползунок «Входной уровень» в Системных настройках); nil — устройство
    /// её не даёт. Общая громкость (элемент 0), иначе громкость первого канала.
    public static func inputVolume(_ deviceID: AudioObjectID) -> Float? {
        guard let element = inputVolumeElements(deviceID).first else {
            return nil
        }
        var address = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput, element: element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    public static func canSetInputVolume(_ deviceID: AudioObjectID) -> Bool {
        inputVolumeElements(deviceID).contains { element in
            var address = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput, element: element)
            var settable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
        }
    }

    /// Выставить громкость входа (общую или всех каналов).
    public static func setInputVolume(_ deviceID: AudioObjectID, _ volume: Float) {
        var value = Float32(min(max(volume, 0), 1))
        for element in inputVolumeElements(deviceID) {
            var address = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput, element: element)
            AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }

    /// Элементы, у которых есть громкость входа: общий (0) или каналы 1…N.
    public static func inputVolumeElements(_ deviceID: AudioObjectID) -> [AudioObjectPropertyElement] {
        var main = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput)
        if AudioObjectHasProperty(deviceID, &main) {
            return [kAudioObjectPropertyElementMain]
        }
        let channels = channels(deviceID, scope: kAudioObjectPropertyScopeInput)
        guard channels > 0 else {
            return []
        }
        return (1 ... UInt32(channels)).filter { element in
            var address = address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeInput, element: element)
            return AudioObjectHasProperty(deviceID, &address)
        }
    }

    /// Слушает ли устройство кто-нибудь, кроме нас (для микрофона — приложение звонка).
    public static func isRunningSomewhere(_ deviceID: AudioObjectID) -> Bool? {
        uint32(deviceID, kAudioDevicePropertyDeviceIsRunningSomewhere).map { $0 != 0 }
    }

    public static func address(_ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                               element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
}
