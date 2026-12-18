import AudioToolbox
import CoreAudio
import Foundation
import ZorkoCore

/// Вход одного устройства Core Audio через AUHAL (`kAudioUnitSubType_HALOutput` с включённым входом).
///
/// Почему не AVAudioEngine: его `inputNode` после смены устройства сообщает формат прежнего устройства
/// (вебка 16 кГц показывалась как 48 кГц, звук не шёл), а для устройства по умолчанию движок создаёт
/// приватный агрегат `CADefaultDeviceAggregate-<pid>-N`, который потом виден всем в списке микрофонов.
/// AUHAL открывает ровно выбранное устройство и отдаёт его настоящий формат.
final class HALInputUnit: @unchecked Sendable {
    let sampleRate: Double
    let channelCount: Int

    private let unit: AudioUnit
    private let capture: RealtimeAudioCapture
    private let bufferList: UnsafeMutableAudioBufferListPointer
    private let maxFrames: Int
    private var storage: [UnsafeMutablePointer<Float>] = []

    /// Открыть устройство и узнать его формат. `makeCapture` получает настоящие частоту и каналы.
    init(deviceID: AudioObjectID,
         makeCapture: (_ channels: Int, _ sampleRate: Double) -> RealtimeAudioCapture) throws {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                                    componentSubType: kAudioUnitSubType_HALOutput,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw HALInputError.noComponent
        }
        var created: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &created), "new")
        guard let created else {
            throw HALInputError.noComponent
        }
        unit = created
        do {
            var enable: UInt32 = 1
            var disable: UInt32 = 0
            let flagSize = UInt32(MemoryLayout<UInt32>.size)
            try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input,
                                                Self.inputElement, &enable, flagSize), "enable input")
            try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output,
                                                Self.outputElement, &disable, flagSize), "disable output")
            var device = deviceID
            try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                                &device, UInt32(MemoryLayout<AudioObjectID>.size)), "device")
            // Формат устройства — на входной стороне входного элемента.
            var hardware = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                                Self.inputElement, &hardware, &size), "hardware format")
            guard hardware.mSampleRate > 0, hardware.mChannelsPerFrame > 0 else {
                throw HALInputError.noFormat
            }
            sampleRate = hardware.mSampleRate
            channelCount = Int(hardware.mChannelsPerFrame)
            // Нам — Float32 по каналам отдельно, на той же частоте (без пересчёта внутри AUHAL).
            var client = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: UInt32(channelCount),
                mBitsPerChannel: 32, mReserved: 0
            )
            try Self.check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                                Self.inputElement, &client, size), "client format")
            var frames: UInt32 = 0
            var framesSize = UInt32(MemoryLayout<UInt32>.size)
            AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                 &frames, &framesSize)
            maxFrames = max(Int(frames), 4096)
        } catch {
            AudioComponentInstanceDispose(created)
            throw error
        }
        capture = makeCapture(channelCount, sampleRate)
        bufferList = AudioBufferList.allocate(maximumBuffers: channelCount)
        for channel in 0 ..< channelCount {
            let memory = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames)
            memory.initialize(repeating: 0, count: maxFrames)
            storage.append(memory)
            bufferList[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(maxFrames * 4),
                                              mData: UnsafeMutableRawPointer(memory))
        }
    }

    deinit {
        stop()
        AudioComponentInstanceDispose(unit)
        storage.forEach { $0.deallocate() }
        free(bufferList.unsafeMutablePointer)
    }

    func start() throws {
        var callback = AURenderCallbackStruct(inputProc: halInputCallback,
                                              inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try Self.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                            &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "callback")
        try Self.check(AudioUnitInitialize(unit), "initialize")
        try Self.check(AudioOutputUnitStart(unit), "start")
    }

    func stop() {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        capture.stop()
    }

    /// Поток устройства: забрать кадры из AUHAL в заранее выделенные буферы и отдать в `RealtimeAudioCapture`.
    func render(flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, time: UnsafePointer<AudioTimeStamp>,
                frames: UInt32) -> OSStatus {
        guard Int(frames) <= maxFrames else {
            return kAudio_ParamError
        }
        for index in 0 ..< bufferList.count {
            bufferList[index].mDataByteSize = frames * 4
            bufferList[index].mData = UnsafeMutableRawPointer(storage[index])
        }
        let status = AudioUnitRender(unit, flags, time, Self.inputElement, frames, bufferList.unsafeMutablePointer)
        if status == noErr {
            capture.receive(bufferList.unsafePointer, frames: Int(frames))
        }
        return status
    }
}

// MARK: - Private

private extension HALInputUnit {
    static let inputElement: AudioUnitElement = 1
    static let outputElement: AudioUnitElement = 0

    static func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr {
            throw HALInputError.status(step, status)
        }
    }
}

enum HALInputError: LocalizedError {
    case noComponent
    case noFormat
    case status(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .noComponent: "нет AUHAL"
        case .noFormat: "устройство не сообщило формат"
        case .status(let step, let status): "\(step): \(status)"
        }
    }
}

/// Входной колбэк AUHAL (C): `refCon` — `HALInputUnit`, живёт дольше запущенного устройства.
private let halInputCallback: AURenderCallback = { refCon, flags, time, _, frames, _ in
    Unmanaged<HALInputUnit>.fromOpaque(refCon).takeUnretainedValue().render(flags: flags, time: time, frames: frames)
}
