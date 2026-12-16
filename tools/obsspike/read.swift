// read.swift: read a camera through AVFoundation and report size, fps and average brightness.
// Usage: swift read.swift [seconds] [camera name substring, default "OBS"]
// Does not save frames (they may contain a face).

import AVFoundation
import Foundation

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1])! : 5
let wanted = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "OBS"

final class Reader: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    var frames = 0, size = "", luma = 0.0, varied = false
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        frames += 1
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), rb = CVPixelBufferGetBytesPerRow(pb)
        size = "\(w)x\(h)"
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return }
        var sum = 0, n = 0, minV = 255, maxV = 0
        for y in stride(from: 0, to: h, by: 16) { for x in stride(from: 0, to: w, by: 16) {
            let p = base + y * rb + x * 4; let v = (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
            sum += v; n += 1; minV = min(minV, v); maxV = max(maxV, v) } }
        luma = Double(sum) / Double(max(n, 1)); varied = maxV - minV > 40
    }
}
let reader = Reader()
let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
guard let cam = devices.first(where: { $0.localizedName.contains(wanted) }) else { print("no camera \(wanted); have \(devices.map(\.localizedName))"); exit(1) }
let session = AVCaptureSession()
session.addInput(try AVCaptureDeviceInput(device: cam))
let out = AVCaptureVideoDataOutput()
out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
out.setSampleBufferDelegate(reader, queue: DispatchQueue(label: "read"))
session.addOutput(out)
session.startRunning()
Thread.sleep(forTimeInterval: 1)
let f0 = reader.frames
Thread.sleep(forTimeInterval: seconds)
session.stopRunning()
print(String(format: "%@: size=%@ fps=%.1f avg luma=%.0f varied=%@", cam.localizedName, reader.size, Double(reader.frames - f0) / seconds, reader.luma, reader.varied ? "yes" : "no"))
