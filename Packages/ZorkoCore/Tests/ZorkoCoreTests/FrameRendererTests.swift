import CoreGraphics
import CoreVideo
import Testing
import ZorkoShared
@testable import ZorkoCore

/// BGRA-кадр с цветными полосами: левая половина красная, правая синяя;
/// верхние и нижние `border` строк — зелёные (их должно срезать кадрирование 4:3 → 16:9).
private func makeFrame(width: Int, height: Int, border: Int = 0) throws -> CVPixelBuffer {
    let buffer = try #require(PixelBufferPool(width: width, height: height).make())
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0 ..< height {
        for x in 0 ..< width {
            let p = base + y * rowBytes + x * 4
            let (r, g, b): (UInt8, UInt8, UInt8)
            if y < border || y >= height - border {
                (r, g, b) = (0, 255, 0)
            } else if x < width / 2 {
                (r, g, b) = (255, 0, 0)
            } else {
                (r, g, b) = (0, 0, 255)
            }
            p[0] = b
            p[1] = g
            p[2] = r
            p[3] = 255
        }
    }
    return buffer
}

/// [r, g, b] пикселя.
private func pixel(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) throws -> [UInt8] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let p = base + y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
    return [p[2], p[1], p[0]]
}

@Suite struct FrameGeometryTests {
    @Test func crop4x3To16x9TakesCenterBand() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 640, sourceHeight: 480, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 0, y: 60, width: 640, height: 360))
    }

    @Test func sameAspectKeepsWholeFrame() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 640, sourceHeight: 480, targetWidth: 640, targetHeight: 480)
        #expect(rect == CGRect(x: 0, y: 0, width: 640, height: 480))
    }

    @Test func crop16x9To4x3TakesCenterColumns() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 1280, sourceHeight: 720, targetWidth: 640, targetHeight: 480)
        #expect(rect == CGRect(x: 160, y: 0, width: 960, height: 720))
    }
}

@Suite struct FrameRendererTests {
    @Test func vgaTo720pCropsTopAndBottom() throws {
        // Зелёные полосы по 60 строк сверху и снизу должны уйти целиком.
        let source = try makeFrame(width: 640, height: 480, border: 60)
        let out = try #require(FrameRenderer().render(source, to: .hd720))
        #expect(CVPixelBufferGetWidth(out) == 1280)
        #expect(CVPixelBufferGetHeight(out) == 720)
        #expect(CVPixelBufferGetPixelFormatType(out) == kCVPixelFormatType_32BGRA)
        #expect(CVPixelBufferGetIOSurface(out) != nil)
        let top = try pixel(out, 100, 2)
        let bottom = try pixel(out, 1200, 717)
        #expect(top[1] < 40 && top[0] > 200)
        #expect(bottom[1] < 40 && bottom[2] > 200)
    }

    @Test func vgaToVgaKeepsImage() throws {
        let source = try makeFrame(width: 640, height: 480)
        let out = try #require(FrameRenderer().render(source, to: .vga))
        #expect(CVPixelBufferGetWidth(out) == 640)
        #expect(CVPixelBufferGetHeight(out) == 480)
        #expect(try pixel(out, 10, 10) == [255, 0, 0])
        #expect(try pixel(out, 630, 470) == [0, 0, 255])
    }
}

@Suite struct PixelConvertTests {
    @Test func infrared640x488CroppedTo480Rows() throws {
        let width = 640, height = 488
        var gray = [UInt8](repeating: 0, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                gray[y * width + x] = y < 480 ? UInt8(x % 256) : 255
            }
        }
        let buffer = try #require(PixelBufferPool(width: 640, height: 480).make())
        CVPixelBufferLockBaseAddress(buffer, [])
        let destination = try #require(CVPixelBufferGetBaseAddress(buffer))
        try gray.withUnsafeBytes { raw in
            try PixelConvert.gray8ToBGRA(source: #require(raw.baseAddress), width: width, rows: 480,
                                         destination: destination,
                                         destinationBytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        #expect(CVPixelBufferGetHeight(buffer) == 480)
        #expect(try pixel(buffer, 7, 0) == [7, 7, 7])
        #expect(try pixel(buffer, 300, 479) == [44, 44, 44])
    }

    @Test func rgb24ToBGRA() throws {
        let rgb: [UInt8] = [10, 20, 30, 40, 50, 60]
        var out = [UInt8](repeating: 0, count: 8)
        try rgb.withUnsafeBytes { src in
            try out.withUnsafeMutableBytes { dst in
                try PixelConvert.rgb24ToBGRA(source: #require(src.baseAddress), width: 2, height: 1,
                                             destination: #require(dst.baseAddress), destinationBytesPerRow: 8)
            }
        }
        #expect(out == [30, 20, 10, 255, 60, 50, 40, 255])
    }
}

@Suite struct ObsOutputTests {
    @Test func vgaTo1080pForObs() throws {
        let source = try makeFrame(width: 640, height: 480, border: 60)
        let out = try #require(FrameRenderer().render(source, to: .hd1080))
        #expect(CVPixelBufferGetWidth(out) == 1920)
        #expect(CVPixelBufferGetHeight(out) == 1080)
        #expect(ObsVirtualCameraSink().formats == [.hd1080])
    }
}

@Suite struct PreviewImageTests {
    /// Превью одинаково строится из кадра любого источника: Kinect 640×480 после подгонки и вебки.
    @Test func previewFromOutputFrame() throws {
        let source = try makeFrame(width: 640, height: 480)
        let output = try #require(FrameRenderer().render(source, to: .hd1080))
        let image = try #require(PreviewImage.make(from: output, width: 480, height: 270))
        #expect(image.width == 480)
        #expect(image.height == 270)

        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Левая половина красная: берём точку слева.
        context.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 1))
        #expect(pixel[0] > 200 && pixel[2] < 40)
    }
}
