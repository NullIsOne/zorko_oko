import CoreVideo
import Testing
import ZorkoCore
import ZorkoInput
import ZorkoTestSupport
@testable import ZorkoInputKinect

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
        #expect(try SyntheticFrames.pixel(buffer, 7, 0) == [7, 7, 7])
        #expect(try SyntheticFrames.pixel(buffer, 300, 479) == [44, 44, 44])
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

@Suite struct KinectSourceTests {
    /// Наклон ограничен диапазоном мотора, и сервисы видят его через `Tiltable`.
    @Test func tiltRangeThroughProtocol() {
        let kinect = KinectSource()
        #expect(kinect.tiltRange == KinectSource.tiltRange)
        #expect(kinect.mode == .color)
        kinect.mode = .infrared
        #expect(kinect.mode == .infrared)
    }
}

@Suite struct KinectDepthTests {
    @Test func shiftMovesDepthAndClearsEdge() {
        // 3×2: [1 2 3 / 4 5 6] сдвиг вправо на 1 и вниз на 1.
        let shifted = KinectSource.shifted([1, 2, 3, 4, 5, 6], width: 3, height: 2, dx: 1, dy: 1)
        #expect(shifted == [0, 0, 0, 0, 1, 2])
        #expect(KinectSource.shifted([1, 2], width: 2, height: 1, dx: 0, dy: 0) == [1, 2])
    }

    @Test func depthToggleThroughProtocol() {
        let kinect: any ProvidesDepth = KinectSource()
        #expect(!kinect.depthEnabled)
        kinect.depthEnabled = true
        #expect(kinect.depthEnabled)
    }
}

@Suite struct ColorSampleTests {
    @Test func averageLumaOfUniformFrame() throws {
        let rgb = [UInt8](repeating: 128, count: 64 * 48 * 3)
        let luma = try rgb.withUnsafeBytes { raw in
            try KinectSource.averageLuma(rgb: #require(raw.baseAddress), width: 64, height: 48)
        }
        #expect(abs(luma - 127.0 / 255) < 0.01)
    }

    /// Первые кадры после переключения в цвет (подстройка экспозиции) в замер не идут.
    @Test func sampleSkipsSettlingFrames() {
        var sample = KinectSource.ColorSample(completion: { _ in }, startedAt: 0)
        for _ in 0 ..< KinectSource.colorSampleSkipFrames {
            sample.add(0.0)
        }
        #expect(!sample.isComplete)
        for _ in 0 ..< KinectSource.colorSampleFrames {
            sample.add(0.5)
        }
        #expect(sample.isComplete)
        #expect(sample.average == 0.5)
    }
}
