// probe.swift: what macOS cameras offer, and how Apple Vision handles their picture.
// Usage: swift probe.swift <outdir> [camera name substring]
// Lists every camera with its formats, grabs a few seconds from the chosen one at its largest format,
// measures fps, saves the last frame (frame.png) and the Vision person mask over it (mask.png),
// and prints face and person-segmentation results.

import AVFoundation
import CoreImage
import Foundation
import Vision

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: probe.swift <outdir> [camera]"); exit(2) }
let outDir = URL(fileURLWithPath: args[1])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let wanted = args.count >= 3 ? args[2].lowercased() : nil

// Camera access (the app running this script needs the Camera permission)
let sem = DispatchSemaphore(value: 0)
var granted = false
AVCaptureDevice.requestAccess(for: .video) { granted = $0; sem.signal() }
sem.wait()
guard granted else { print("camera access denied"); exit(1) }

let discovery = AVCaptureDevice.DiscoverySession(
    deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
    mediaType: .video, position: .unspecified)
for d in discovery.devices {
    print("camera: \(d.localizedName) [\(d.deviceType.rawValue)] model=\(d.modelID)")
    var seen = Set<String>()
    for f in d.formats {
        let dim = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
        let fourcc = String(bytes: [24, 16, 8, 0].map { UInt8((sub >> $0) & 0xff) }, encoding: .ascii) ?? "?"
        let fps = f.videoSupportedFrameRateRanges.map { String(format: "%.0f", $0.maxFrameRate) }.joined(separator: "/")
        let key = "\(dim.width)x\(dim.height) \(fourcc) \(fps)fps"
        if seen.insert(key).inserted { print("  \(key)") }
    }
}

guard let device = discovery.devices.first(where: { wanted == nil || $0.localizedName.lowercased().contains(wanted!) })
else { print("no camera matches"); exit(1) }

// Largest format, best frame rate
let best = device.formats.max { a, b in
    let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
    let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
    let pa = Int(da.width) * Int(da.height), pb = Int(db.width) * Int(db.height)
    if pa != pb { return pa < pb }
    return (a.videoSupportedFrameRateRanges.first?.maxFrameRate ?? 0) < (b.videoSupportedFrameRateRanges.first?.maxFrameRate ?? 0)
}!
try device.lockForConfiguration()
device.activeFormat = best
device.unlockForConfiguration()
let dim = CMVideoFormatDescriptionGetDimensions(best.formatDescription)

final class Grabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var frames = 0
    var first: Date?
    var last: CVPixelBuffer?
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        if first == nil { first = Date() }
        frames += 1
        last = CMSampleBufferGetImageBuffer(sb)
    }
}
let session = AVCaptureSession()
session.addInput(try AVCaptureDeviceInput(device: device))
let output = AVCaptureVideoDataOutput()
output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
let grabber = Grabber()
output.setSampleBufferDelegate(grabber, queue: DispatchQueue(label: "grab"))
session.addOutput(output)
session.startRunning()
Thread.sleep(forTimeInterval: 5)
session.stopRunning()

let span = grabber.first.map { Date().timeIntervalSince($0) } ?? 0
print(String(format: "grab: %@ %dx%d frames=%d fps=%.1f", device.localizedName, dim.width, dim.height,
             grabber.frames, span > 0 ? Double(grabber.frames) / span : 0))
guard let px = grabber.last else { print("no frames"); exit(1) }

let ctx = CIContext()
let image = CIImage(cvPixelBuffer: px)
func save(_ img: CIImage, _ name: String) {
    try? ctx.writePNGRepresentation(of: img, to: outDir.appendingPathComponent(name),
                                    format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
}
save(image, "frame.png")

let faceReq = VNDetectFaceRectanglesRequest()
let segReq = VNGeneratePersonSegmentationRequest()
segReq.qualityLevel = .accurate
try VNImageRequestHandler(cvPixelBuffer: px).perform([faceReq, segReq])
let faces = faceReq.results ?? []
print("vision: faces=\(faces.count)" + (faces.first.map { String(format: " face_width=%.0f%%", $0.boundingBox.width * 100) } ?? ""))
if let mask = segReq.results?.first?.pixelBuffer {
    var m = CIImage(cvPixelBuffer: mask)
    m = m.transformed(by: CGAffineTransform(scaleX: image.extent.width / m.extent.width,
                                            y: image.extent.height / m.extent.height))
    // Background dimmed and tinted, person as is
    let bg = image.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.35, kCIInputSaturationKey: 0.2])
    let out = image.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: m])
    save(out, "mask.png")
    print("vision: person mask saved")
}
