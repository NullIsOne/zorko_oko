import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import os
import ZorkoCore

/// Вывод звука в устройство Core Audio по UID через AUHAL: в скрытый вход «Zvonko Microphone Feed» своего
/// плагина. Конвейер пишет моно 48 кГц в кольцо, колбэк устройства на потоке реального времени
/// забирает его и раскладывает по каналам устройства. AUHAL сам приводит 48 кГц к частоте устройства.
///
/// Задержка держится в пределах: пока в кольце меньше `targetFrames`, отдаём тишину (набираем запас против
/// рывков источника), больше `maxFrames` — выбрасываем старое до `targetFrames` (часы источника и устройства
/// расходятся, задержка иначе росла бы).
public final class DeviceAudioSink: AudioSink, @unchecked Sendable {
    public let deviceName: String
    public let deviceUID: String
    /// Чьё `DeviceIsRunningSomewhere` значит «звонок слушает»; nil — определить нельзя.
    public let listenedDeviceUID: String?

    public static let targetLatency: TimeInterval = 0.015
    public static let maxLatency: TimeInterval = 0.06
    /// Спад пика отданного звука на колбэк: примерно вдвое за секунду при колбэках по ~10 мс.
    static let peakDecay: Float = 0.993

    private let ring: AudioRingBuffer
    private let targetFrames: Int
    private let maxFrames: Int
    private let scratch: UnsafeMutablePointer<Float>
    private let scratchFrames = 4096
    private let lock = NSLock()
    // Под `lock`.
    private var unit: AudioUnit?
    private var deviceID: AudioObjectID?
    // Только на потоке устройства (и в `connect` до старта).
    private var priming = true
    private let statsLock = NSLock()
    private var lockedStats = (underruns: 0, dropped: 0, delivered: 0, peak: Float(0))

    public init(deviceName: String, deviceUID: String, listenedDeviceUID: String?) {
        self.deviceName = deviceName
        self.deviceUID = deviceUID
        self.listenedDeviceUID = listenedDeviceUID
        let rate = AudioSinkFormat.sampleRate
        targetFrames = Int(rate * Self.targetLatency)
        maxFrames = Int(rate * Self.maxLatency)
        ring = AudioRingBuffer(capacity: Int(rate))
        scratch = .allocate(capacity: scratchFrames)
    }

    deinit {
        disconnect()
        scratch.deallocate()
    }

    /// Свой микрофон: пишем в скрытый вход, звонок слушает «Zvonko Microphone».
    public static func zvonkoMicrophone() -> DeviceAudioSink {
        DeviceAudioSink(deviceName: ZvonkoIdentity.microphoneName, deviceUID: ZvonkoIdentity.feedUID,
                        listenedDeviceUID: ZvonkoIdentity.microphoneUID)
    }

    public var isConnected: Bool {
        lock.withLock {
            guard let deviceID else {
                return false
            }
            // Устройство могли удалить (плагин сняли, coreaudiod перезапустился).
            return AudioHAL.uid(deviceID) == deviceUID
        }
    }

    @discardableResult
    public func connectIfNeeded() -> Bool {
        if isConnected {
            return true
        }
        disconnect()
        guard let id = AudioHAL.deviceID(forUID: deviceUID) else {
            return false
        }
        do {
            try connect(to: id)
            Self.log.notice("audio sink connected: \(self.deviceName, privacy: .public)")
            return true
        } catch {
            Self.log.error("audio sink \(self.deviceName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            disconnect()
            return false
        }
    }

    public func write(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress else {
            return
        }
        ring.write(base, frames: samples.count)
    }

    public var isListened: Bool? {
        guard let listenedDeviceUID, let id = AudioHAL.deviceID(forUID: listenedDeviceUID) else {
            return nil
        }
        return AudioHAL.isRunningSomewhere(id)
    }

    public var stats: AudioSinkStats {
        let counters = statsLock.withLock { lockedStats }
        return AudioSinkStats(bufferedMs: Double(ring.available) / AudioSinkFormat.sampleRate * 1000,
                              underruns: counters.underruns, dropped: counters.dropped,
                              deliveredFrames: counters.delivered, deliveredPeak: counters.peak)
    }

    public func disconnect() {
        let old = lock.withLock { () -> AudioUnit? in
            defer {
                unit = nil
                deviceID = nil
            }
            return unit
        }
        if let old {
            AudioOutputUnitStop(old)
            AudioUnitUninitialize(old)
            AudioComponentInstanceDispose(old)
        }
        ring.reset()
    }

    /// Поток устройства: моно из кольца в `frames` кадров каждого канала.
    func render(_ data: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        var offset = 0
        var blockPeak: Float = 0
        while offset < frames {
            let count = min(frames - offset, scratchFrames)
            fill(scratch, frames: count)
            var peak: Float = 0
            vDSP_maxmgv(scratch, 1, &peak, vDSP_Length(count))
            blockPeak = max(blockPeak, peak)
            for buffer in buffers {
                guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                    continue
                }
                let channels = max(1, Int(buffer.mNumberChannels))
                for channel in 0 ..< channels {
                    // Одно и то же моно во все каналы (буферы могут чередовать каналы).
                    var zero: Float = 0
                    vDSP_vsadd(scratch, 1, &zero, out + offset * channels + channel, vDSP_Stride(channels),
                               vDSP_Length(count))
                }
            }
            offset += count
        }
        statsLock.withLock {
            lockedStats.delivered += frames
            lockedStats.peak = max(lockedStats.peak * Self.peakDecay, blockPeak)
        }
    }
}

// MARK: - Private

private extension DeviceAudioSink {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    enum SinkError: LocalizedError {
        case noComponent
        case status(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case .noComponent: "нет AUHAL"
            case .status(let step, let status): "\(step): \(status)"
            }
        }
    }

    static func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr {
            throw SinkError.status(step, status)
        }
    }

    func connect(to id: AudioObjectID) throws {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                                    componentSubType: kAudioUnitSubType_HALOutput,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw SinkError.noComponent
        }
        var newUnit: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &newUnit), "new")
        guard let newUnit else {
            throw SinkError.noComponent
        }
        lock.withLock { unit = newUnit }
        var deviceID = id
        try Self.check(AudioUnitSetProperty(newUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                            &deviceID, UInt32(MemoryLayout<AudioObjectID>.size)), "device")
        let channels = max(1, min(2, AudioHAL.channels(id, scope: kAudioObjectPropertyScopeOutput)))
        var format = AudioStreamBasicDescription(
            mSampleRate: AudioSinkFormat.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0
        )
        try Self.check(AudioUnitSetProperty(newUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                            &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "format")
        var callback = AURenderCallbackStruct(inputProc: deviceAudioSinkRender,
                                              inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try Self.check(AudioUnitSetProperty(newUnit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                            &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "callback")
        try Self.check(AudioUnitInitialize(newUnit), "initialize")
        priming = true
        ring.reset()
        try Self.check(AudioOutputUnitStart(newUnit), "start")
        lock.withLock { self.deviceID = id }
    }

    /// Поток устройства: держим задержку между `targetFrames` и `maxFrames`.
    func fill(_ output: UnsafeMutablePointer<Float>, frames: Int) {
        let available = ring.available
        if available > maxFrames {
            let dropped = ring.discard(keeping: targetFrames)
            statsLock.withLock { lockedStats.dropped += dropped }
        }
        if priming {
            guard ring.available >= targetFrames else {
                output.update(repeating: 0, count: frames)
                return
            }
            priming = false
        }
        let got = ring.read(into: output, frames: frames)
        if got < frames {
            // Источник не успел: тишина и снова набираем запас.
            priming = true
            statsLock.withLock { lockedStats.underruns += 1 }
        }
    }
}

/// Колбэк AUHAL (C): `refCon` — `DeviceAudioSink`, живёт дольше устройства (отключается в `deinit`).
private let deviceAudioSinkRender: AURenderCallback = { refCon, _, _, _, frames, data in
    guard let data else {
        return noErr
    }
    Unmanaged<DeviceAudioSink>.fromOpaque(refCon).takeUnretainedValue().render(data, frames: Int(frames))
    return noErr
}
