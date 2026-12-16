// analyze.swift: how well Kinect depth covers a person, per capture made by tools/kgrab (rgb + reg).
// Usage: swift analyze.swift <capture dir> [frame index]
// Prints one line: face box, share of face/body pixels with depth, median face distance.
// Uses Apple Vision on the color frame (face rectangle + person segmentation).

import Foundation
import Vision
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: analyze.swift <dir> [frame]"); exit(2) }
let dir = URL(fileURLWithPath: args[1])
let w = 640, h = 480
let rgbSize = w * h * 3, depthSize = w * h * 2

let video = try Data(contentsOf: dir.appendingPathComponent("video.raw"))
let depth = try Data(contentsOf: dir.appendingPathComponent("depth_mm.raw"))
let videoFrames = video.count / rgbSize, depthFrames = depth.count / depthSize
var idx = args.count >= 3 ? Int(args[2])! : min(videoFrames, depthFrames) / 2
idx = min(idx, min(videoFrames, depthFrames) - 1)

let rgb = video.subdata(in: idx * rgbSize ..< (idx + 1) * rgbSize)
let mm: [UInt16] = depth.subdata(in: idx * depthSize ..< (idx + 1) * depthSize).withUnsafeBytes {
    Array($0.bindMemory(to: UInt16.self))
}

// RGB24 -> CGImage
let provider = CGDataProvider(data: rgb as CFData)!
let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: w * 3,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!

let faceReq = VNDetectFaceRectanglesRequest()
let segReq = VNGeneratePersonSegmentationRequest()
segReq.qualityLevel = .accurate
segReq.outputPixelFormat = kCVPixelFormatType_OneComponent8
try VNImageRequestHandler(cgImage: image).perform([faceReq, segReq])

func stats(_ inside: (Int, Int) -> Bool) -> (total: Int, valid: Int, median: Int) {
    var vals: [Int] = []; var total = 0
    for y in 0..<h { for x in 0..<w where inside(x, y) {
        total += 1
        let d = Int(mm[y * w + x]); if d > 0 { vals.append(d) }
    } }
    vals.sort()
    return (total, vals.count, vals.isEmpty ? 0 : vals[vals.count / 2])
}

var out = "frame=\(idx)"
if let face = faceReq.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
    let b = face.boundingBox // normalised, origin bottom-left
    let x0 = Int(b.minX * Double(w)), x1 = Int(b.maxX * Double(w))
    let y0 = Int((1 - b.maxY) * Double(h)), y1 = Int((1 - b.minY) * Double(h))
    let s = stats { x, y in x >= x0 && x < x1 && y >= y0 && y < y1 }
    out += " face=\(x0),\(y0),\(x1 - x0),\(y1 - y0) face_depth=\(s.total > 0 ? 100 * s.valid / s.total : 0)% face_mm=\(s.median)"
} else {
    out += " face=none"
}

if let mask = segReq.results?.first?.pixelBuffer {
    CVPixelBufferLockBaseAddress(mask, .readOnly)
    let mw = CVPixelBufferGetWidth(mask), mh = CVPixelBufferGetHeight(mask)
    let row = CVPixelBufferGetBytesPerRow(mask)
    let base = CVPixelBufferGetBaseAddress(mask)!.assumingMemoryBound(to: UInt8.self)
    let s = stats { x, y in base[(y * mh / h) * row + (x * mw / w)] > 127 }
    CVPixelBufferUnlockBaseAddress(mask, .readOnly)
    out += " body_px=\(s.total) body_depth=\(s.total > 0 ? 100 * s.valid / s.total : 0)% body_mm=\(s.median)"
}
print(out)
