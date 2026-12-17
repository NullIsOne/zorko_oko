import CoreGraphics
import CoreVideo
import Testing
import ZorkoCore
import ZorkoTestSupport

@Suite struct FrameRendererTests {
    @Test func vgaTo720pCropsTopAndBottom() throws {
        // Зелёные полосы по 60 строк сверху и снизу должны уйти целиком.
        let source = try SyntheticFrames.bars(width: 640, height: 480, border: 60)
        let out = try #require(FrameRenderer().render(source, to: .hd720))
        #expect(CVPixelBufferGetWidth(out) == 1280)
        #expect(CVPixelBufferGetHeight(out) == 720)
        #expect(CVPixelBufferGetPixelFormatType(out) == kCVPixelFormatType_32BGRA)
        #expect(CVPixelBufferGetIOSurface(out) != nil)
        let top = try SyntheticFrames.pixel(out, 100, 2)
        let bottom = try SyntheticFrames.pixel(out, 1200, 717)
        #expect(top[1] < 40 && top[0] > 200)
        #expect(bottom[1] < 40 && bottom[2] > 200)
    }

    @Test func vgaToVgaKeepsImage() throws {
        let source = try SyntheticFrames.bars(width: 640, height: 480)
        let out = try #require(FrameRenderer().render(source, to: .vga))
        #expect(CVPixelBufferGetWidth(out) == 640)
        #expect(CVPixelBufferGetHeight(out) == 480)
        #expect(try SyntheticFrames.pixel(out, 10, 10) == [255, 0, 0])
        #expect(try SyntheticFrames.pixel(out, 630, 470) == [0, 0, 255])
    }

    /// Формат OBS Virtual Camera.
    @Test func vgaTo1080p() throws {
        let source = try SyntheticFrames.bars(width: 640, height: 480, border: 60)
        let out = try #require(FrameRenderer().render(source, to: .hd1080))
        #expect(CVPixelBufferGetWidth(out) == 1920)
        #expect(CVPixelBufferGetHeight(out) == 1080)
    }
}

@Suite struct PreviewImageTests {
    /// Превью одинаково строится из кадра любого источника: Kinect 640×480 после подгонки и вебки.
    @Test func previewFromOutputFrame() throws {
        let source = try SyntheticFrames.bars(width: 640, height: 480)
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

@Suite struct PlaceholderImageTests {
    @Test func placeholderHasOutputSize() throws {
        let buffer = try #require(PlaceholderImage.make(title: "Kinect не подключён", subtitle: "—", format: .hd1080))
        #expect(CVPixelBufferGetWidth(buffer) == 1920)
        #expect(CVPixelBufferGetHeight(buffer) == 1080)
        // Угол — тёмный фон.
        let corner = try SyntheticFrames.pixel(buffer, 0, 0)
        #expect(corner.allSatisfy { $0 < 60 })
    }
}
