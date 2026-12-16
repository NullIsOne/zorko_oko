// spike.swift: can a third-party process feed frames into the OBS Virtual Camera sink stream?
// Usage: swift spike.swift [seconds]
// 1. Lists CMIO devices and their streams (direction, formats).
// 2. Finds "OBS Virtual Camera", opens its sink stream queue and writes solid-colour BGRA frames.
// 3. Meanwhile captures from the same camera via AVFoundation and reports the colour it sees.

import AVFoundation
import CoreMediaIO
import Foundation

func addr(_ sel: Int) -> CMIOObjectPropertyAddress {
    CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(sel),
                              mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                              mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
}
func ids(_ obj: CMIOObjectID, _ sel: Int) -> [CMIOObjectID] {
    var a = addr(sel); var size: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var out = [CMIOObjectID](repeating: 0, count: Int(size) / 4); var used: UInt32 = 0
    CMIOObjectGetPropertyData(obj, &a, 0, nil, size, &used, &out)
    return Array(out.prefix(Int(used) / 4))
}
func str(_ obj: CMIOObjectID, _ sel: Int) -> String? {
    var a = addr(sel); var v: Unmanaged<CFString>?; var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, &v) == noErr else { return nil }
    return v?.takeRetainedValue() as String?
}
func u32(_ obj: CMIOObjectID, _ sel: Int) -> UInt32? {
    var a = addr(sel); var v: UInt32 = 0; var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(obj, &a, 0, nil, 4, &used, &v) == noErr else { return nil }
    return v
}
func formatDesc(_ stream: CMIOObjectID) -> String {
    var a = addr(Int(kCMIOStreamPropertyFormatDescription)); var v: Unmanaged<CMFormatDescription>?; var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(stream, &a, 0, nil, UInt32(MemoryLayout<Unmanaged<CMFormatDescription>?>.size), &used, &v) == noErr,
          let fd = v?.takeRetainedValue() else { return "?" }
    let d = CMVideoFormatDescriptionGetDimensions(fd)
    let st = CMFormatDescriptionGetMediaSubType(fd)
    let cc = String(bytes: [UInt8(st >> 24 & 255), UInt8(st >> 16 & 255), UInt8(st >> 8 & 255), UInt8(st & 255)], encoding: .ascii) ?? "\(st)"
    return "\(d.width)x\(d.height) \(cc)"
}

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1])! : 6
let devices = ids(CMIOObjectID(kCMIOObjectSystemObject), Int(kCMIOHardwarePropertyDevices))
print("CMIO devices: \(devices.count)")
var obsDevice: CMIOObjectID?
var obsStreams: [CMIOObjectID] = []
for d in devices {
    let name = str(d, Int(kCMIOObjectPropertyName)) ?? "?"
    let uid = str(d, Int(kCMIODevicePropertyDeviceUID)) ?? "?"
    let streams = ids(d, Int(kCMIODevicePropertyStreams))
    print("- \(name) uid=\(uid) streams=\(streams.count)")
    for s in streams {
        print("    stream \(s) direction=\(u32(s, Int(kCMIOStreamPropertyDirection)).map(String.init) ?? "?") format=\(formatDesc(s))")
    }
    if name.contains("OBS") { obsDevice = d; obsStreams = streams }
}
guard let dev = obsDevice else { print("RESULT: OBS Virtual Camera device not visible"); exit(1) }
guard obsStreams.count >= 2 else { print("RESULT: OBS device has \(obsStreams.count) stream(s), no sink"); exit(1) }

// Sink = stream with direction 0? print both and pick the one that is not the first (OBS adds source then sink).
let sink = obsStreams[1]
var queueOut: Unmanaged<CMSimpleQueue>?
let st = CMIOStreamCopyBufferQueue(sink, { _, _, _ in }, nil, &queueOut)
print("CMIOStreamCopyBufferQueue(sink=\(sink)) -> \(st)")
guard st == noErr, let queue = queueOut?.takeRetainedValue() else { print("RESULT: cannot get sink queue"); exit(1) }
let startStatus = CMIODeviceStartStream(dev, sink)
print("CMIODeviceStartStream -> \(startStatus), queue capacity \(CMSimpleQueueGetCapacity(queue))")

// Capture side.
final class Grabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    var frames = 0; var last = (0, 0, 0); var size = ""; var corner = (0, 0, 0)
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        frames += 1
        size = "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))"
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let q = base.assumingMemoryBound(to: UInt8.self) + 5 * CVPixelBufferGetBytesPerRow(pb) + 5 * 4
            corner = (Int(q[2]), Int(q[1]), Int(q[0]))
        }
        if CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(pb) {
            let p = base.assumingMemoryBound(to: UInt8.self) + (CVPixelBufferGetHeight(pb) / 2) * CVPixelBufferGetBytesPerRow(pb) + (CVPixelBufferGetWidth(pb) / 2) * 4
            last = (Int(p[2]), Int(p[1]), Int(p[0]))
        }
    }
}
let grabber = Grabber()
let session = AVCaptureSession()
let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified)
print("AVFoundation cameras: \(discovery.devices.map(\.localizedName))")
if ProcessInfo.processInfo.environment["NOCAPTURE"] == nil, let cam = discovery.devices.first(where: { $0.localizedName.contains("OBS") }), let input = try? AVCaptureDeviceInput(device: cam) {
    session.addInput(input)
    let out = AVCaptureVideoDataOutput()
    out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    out.setSampleBufferDelegate(grabber, queue: DispatchQueue(label: "grab"))
    session.addOutput(out)
    session.startRunning()
} else { print("capture: OBS camera not available to AVFoundation (permission?)") }

// Writer: 1280x720 BGRA, colour changes every second (red, green, blue).
let w = Int(ProcessInfo.processInfo.environment["W"] ?? "1280")!, h = Int(ProcessInfo.processInfo.environment["H"] ?? "720")!
let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
var enqueued = 0, dropped = 0
let colors: [(UInt8, UInt8, UInt8)] = [(255, 0, 0), (0, 255, 0), (0, 0, 255)]
let t0 = Date()
var lastPrint = -1
while Date().timeIntervalSince(t0) < seconds {
    let sec = Int(Date().timeIntervalSince(t0))
    let c = colors[sec % 3]
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
    let rb = CVPixelBufferGetBytesPerRow(pb!)
    var pattern: UInt32 = UInt32(c.2) | UInt32(c.1) << 8 | UInt32(c.0) << 16 | 0xFF00_0000
    memset_pattern4(base, &pattern, rb * h)
    CVPixelBufferUnlockBaseAddress(pb!, [])
    var fd: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb!, formatDescriptionOut: &fd)
    let now = CMClockGetTime(CMClockGetHostTimeClock())
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: now, decodeTimeStamp: .invalid)
    var sb: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb!, formatDescription: fd!, sampleTiming: &timing, sampleBufferOut: &sb)
    if CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) {
        let el = Unmanaged.passRetained(sb!).toOpaque()
        if CMSimpleQueueEnqueue(queue, element: el) == noErr { enqueued += 1 } else { Unmanaged<CMSampleBuffer>.fromOpaque(el).release(); dropped += 1 }
    } else { dropped += 1 }
    if sec != lastPrint {
        lastPrint = sec
        print("queue count \(CMSimpleQueueGetCount(queue))"); print(String(format: "t=%ds wrote rgb=%@ enqueued=%d dropped=%d | captured frames=%d centre rgb=%@", sec, "\(c)", enqueued, dropped, grabber.frames, "\(grabber.last)"))
    }
    Thread.sleep(forTimeInterval: 1.0 / 30)
}
session.stopRunning()
CMIODeviceStopStream(dev, sink)
print("captured size=\(grabber.size) corner rgb=\(grabber.corner)")
print("RESULT: enqueued=\(enqueued) dropped=\(dropped) captured=\(grabber.frames) last centre rgb=\(grabber.last)")
