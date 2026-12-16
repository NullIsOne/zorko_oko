import CoreMediaIO
import Foundation
import os
import ZorkoShared

/// CMIO-клиент: находит виртуальную камеру, открывает её sink-поток и кладёт туда кадры.
/// Расширение камеры пересылает их в поток, который видят приложения звонков.
/// Проверено на OBS Virtual Camera 30.0.2 (tools/obsspike): sink-поток принимает кадры от чужого процесса.
private let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "sink")

open class CMIOSinkWriter: FrameSink, @unchecked Sendable {
    public struct DeviceInfo: Sendable {
        public let id: CMIOObjectID
        public let name: String?
        public let uid: String?
    }

    public let cameraName: String
    public let formats: [OutputFormat]
    private let matches: @Sendable (DeviceInfo) -> Bool

    private let lock = NSLock()
    // Под `lock`.
    private var deviceID: CMIOObjectID = 0
    private var streamID: CMIOStreamID = 0
    private var queue: CMSimpleQueue?

    public init(cameraName: String, formats: [OutputFormat], matches: @escaping @Sendable (DeviceInfo) -> Bool) {
        self.cameraName = cameraName
        self.formats = formats
        self.matches = matches
    }

    deinit {
        disconnect()
    }

    public var isConnected: Bool { lock.withLock { queue != nil } }

    /// `DeviceIsRunningSomewhere` учитывает всех клиентов устройства. Если наш sink-поток в этом процессе
    /// не считается «запуском» (`DeviceIsRunning` = 0), то «где-то запущено» значит: камеру читает
    /// приложение звонка. Иначе отличить себя от звонка нельзя — nil.
    public var isOutputInUse: Bool? {
        let device = lock.withLock { queue == nil ? nil : deviceID }
        guard let device,
              let somewhere = CMIO.uint32(of: device, selector: Int(kCMIODevicePropertyDeviceIsRunningSomewhere)),
              let here = CMIO.uint32(of: device, selector: Int(kCMIODevicePropertyDeviceIsRunning))
        else {
            return nil
        }
        return here == 0 ? somewhere != 0 : nil
    }

    @discardableResult
    public func connectIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if queue != nil {
            // Устройство могло исчезнуть (расширение обновили или выключили).
            if CMIO.devices().contains(deviceID) {
                return true
            }
            log.notice("\(self.cameraName, privacy: .public) disappeared, reconnecting")
            resetLocked()
        }
        guard let device = CMIO.devices().map(CMIO.info).first(where: matches) else {
            return false
        }
        guard let sink = CMIO.streams(of: device.id).first(where: { CMIO.direction(of: $0) == CMIO.sinkDirection })
        else { return false }

        var queueOut: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(sink, { _, _, _ in }, nil, &queueOut) == noErr,
              let queue = queueOut?.takeRetainedValue() else { return false }
        guard CMIODeviceStartStream(device.id, sink) == noErr else {
            return false
        }
        self.deviceID = device.id
        self.streamID = sink
        self.queue = queue
        log.notice("connected to \(self.cameraName, privacy: .public), sink queue \(CMSimpleQueueGetCapacity(queue))")
        return true
    }

    public func send(_ pixelBuffer: CVPixelBuffer, time: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        guard let queue else {
            return
        }
        // Очередь полна — расширение не успевает забирать: пропускаем кадр, а не копим задержку.
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue),
              let sampleBuffer = SampleBuffers.make(pixelBuffer, time: time) else { return }
        let element = Unmanaged.passRetained(sampleBuffer).toOpaque()
        if CMSimpleQueueEnqueue(queue, element: element) != noErr {
            Unmanaged<CMSampleBuffer>.fromOpaque(element).release()
        }
    }

    public func disconnect() {
        lock.withLock { resetLocked() }
    }
}

// MARK: - Private

private extension CMIOSinkWriter {
    func resetLocked() {
        if queue != nil { CMIODeviceStopStream(deviceID, streamID) }
        queue = nil
        deviceID = 0
        streamID = 0
    }
}

/// Тонкие обёртки над C API CoreMediaIO.
enum CMIO {
    /// Направление потока: 1 — к приложению (source, его читают звонки), 0 — в устройство (sink).
    static let sinkDirection: UInt32 = 0

    static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func objectIDs(of object: CMIOObjectID, selector: Int) -> [CMIOObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &ids) == noErr else {
            return []
        }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    static func string(of object: CMIOObjectID, selector: Int) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &value) == noErr else {
            return nil
        }
        return value?.takeRetainedValue() as String?
    }

    static func uint32(of object: CMIOObjectID, selector: Int) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, 4, &used, &value) == noErr else {
            return nil
        }
        return value
    }

    static func direction(of stream: CMIOStreamID) -> UInt32? {
        uint32(of: stream, selector: Int(kCMIOStreamPropertyDirection))
    }

    static func devices() -> [CMIOObjectID] {
        objectIDs(of: CMIOObjectID(kCMIOObjectSystemObject), selector: Int(kCMIOHardwarePropertyDevices))
    }

    static func info(_ device: CMIOObjectID) -> CMIOSinkWriter.DeviceInfo {
        .init(id: device,
              name: string(of: device, selector: Int(kCMIOObjectPropertyName)),
              uid: string(of: device, selector: Int(kCMIODevicePropertyDeviceUID)))
    }

    static func streams(of device: CMIOObjectID) -> [CMIOStreamID] {
        objectIDs(of: device, selector: Int(kCMIODevicePropertyStreams))
    }
}
