import CoreAudio
import Foundation
import os
import ZorkoCore

/// Источник опоры для эхоподавления: что играет из динамиков Mac. В приложении — `SystemAudioTap`
/// (macOS 14.2+), в тестах — фейк.
public protocol EchoReferenceSource: AnyObject, Sendable {
    /// Запустить; звук — кусками на рабочем потоке. Бросает, если tap не создать.
    func start(onChunk: @escaping @Sendable (AudioChunk) -> Void) throws
    func stop()
}

/// Запись системного звука через Core Audio process tap: весь звук Mac, кроме нашего процесса (иначе в опору
/// попал бы наш же вывод в «Zvonko Microphone»). Первый запуск спрашивает разрешение «Запись системного звука»
/// (`NSAudioCaptureUsageDescription`); без него tap отдаёт тишину.
///
/// Tap подключается к приватному агрегату (его не видно в списках устройств), звук берётся IOProc агрегата
/// и через `RealtimeAudioCapture` уходит на рабочий поток.
@available(macOS 14.2, *)
public final class SystemAudioTap: EchoReferenceSource, @unchecked Sendable {
    private let lock = NSLock()
    // Под `lock`.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var capture: RealtimeAudioCapture?

    public init() {}

    deinit {
        stop()
    }

    public func start(onChunk: @escaping @Sendable (AudioChunk) -> Void) throws {
        stop()
        let ownProcess = Self.ownProcessObject()
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcess.map { [$0] } ?? [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        description.name = "Zvonko Echo Reference"
        var tap = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tap), "create tap")
        do {
            let format = try Self.tapFormat(tap)
            let aggregate = try Self.makeAggregate(tapUID: description.uuid.uuidString)
            let capture = RealtimeAudioCapture(channelCount: Int(format.mChannelsPerFrame), sampleRate: format.mSampleRate,
                                               maxChunk: 0.01, onChunk: onChunk)
            var procID: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil) { _, input, _, _, _ in
                let frames = Int(input.pointee.mBuffers.mDataByteSize) / Int(format.mBytesPerFrame)
                if frames > 0 {
                    capture.receive(input, frames: frames)
                }
            }
            try Self.check(status, "io proc")
            try Self.check(AudioDeviceStart(aggregate, procID), "start")
            lock.withLock {
                self.tapID = tap
                self.aggregateID = aggregate
                self.ioProcID = procID
                self.capture = capture
            }
            Self.log.notice("system audio tap: \(format.mChannelsPerFrame) ch, \(format.mSampleRate) Hz")
        } catch {
            AudioHardwareDestroyProcessTap(tap)
            throw error
        }
    }

    public func stop() {
        let (tap, aggregate, procID, capture) = lock.withLock {
            defer {
                tapID = AudioObjectID(kAudioObjectUnknown)
                aggregateID = AudioObjectID(kAudioObjectUnknown)
                ioProcID = nil
                self.capture = nil
            }
            return (tapID, aggregateID, ioProcID, self.capture)
        }
        if aggregate != kAudioObjectUnknown {
            AudioDeviceStop(aggregate, procID)
            if let procID {
                AudioDeviceDestroyIOProcID(aggregate, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
        }
        capture?.stop()
    }
}

// MARK: - Private

@available(macOS 14.2, *)
private extension SystemAudioTap {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    enum TapError: LocalizedError {
        case status(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case .status(let step, let status): "\(step): \(status)"
            }
        }
    }

    static func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr {
            throw TapError.status(step, status)
        }
    }

    /// Наш процесс в Core Audio — чтобы исключить свой звук из опоры.
    static func ownProcessObject() -> AudioObjectID? {
        var address = AudioHAL.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioHAL.address(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "tap format")
        return format
    }

    /// Приватный агрегат: часы — устройство вывода по умолчанию, вход — наш tap.
    static func makeAggregate(tapUID: String) throws -> AudioObjectID {
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Zvonko Echo Reference",
            kAudioAggregateDeviceUIDKey: "io.github.nullisone.zvonko.echo-reference.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
        ]
        if let output = defaultOutputUID() {
            description[kAudioAggregateDeviceMainSubDeviceKey] = output
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
        }
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate), "aggregate")
        return aggregate
    }

    static func defaultOutputUID() -> String? {
        AudioHAL.uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
            .flatMap { AudioHAL.uid(AudioObjectID($0)) }
    }
}
