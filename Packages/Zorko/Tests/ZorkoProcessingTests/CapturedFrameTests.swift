import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Анализатор, у которого маска готова со второго кадра (как у Vision), и только если её просят.
private final class LateMaskAnalyzer: FrameAnalyzer, @unchecked Sendable {
    private(set) var requirements: [FrameRequirements] = []

    func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        self.requirements.append(requirements)
        var result = frame
        if self.requirements.filter({ $0.contains(.personMask) }).count > 1 {
            result.personMask = personMask()
        }
        return result
    }
}

@Suite struct CapturedFrameTests {
    /// Снимок ждёт маску, хотя эффектам она не нужна, и потом её больше не просит.
    @Test func captureWaitsForMask() throws {
        let analyzer = LateMaskAnalyzer()
        let time = Box<TimeInterval>(100)
        let pipeline = FramePipeline(sink: FakeFrameSink(), analyzer: analyzer) { time.value }
        let captured = Box<[CapturedFrame?]>([])
        let source = try checkerFrame()
        pipeline.captureFrame { frame in captured.update { $0.append(frame) } }
        for index in 1 ... 3 {
            pipeline.push(VideoFrame(pixelBuffer: source))
            pipeline.waitUntilIdle()
            #expect(captured.value.count == (index == 1 ? 0 : 1))
        }
        let frame = try #require(captured.value.compactMap { $0 }.first).frame
        #expect(frame.personMask != nil)
        #expect(frame.pixelBuffer !== source)
        #expect(try SyntheticFrames.pixel(frame.pixelBuffer, 30, 28) == SyntheticFrames.pixel(source, 30, 28))
        #expect(analyzer.requirements == [[.personMask], [.personMask], []])
    }

    /// Маски нет до срока — снимок без неё; кадров нет вовсе — nil.
    @Test func captureTimesOut() throws {
        let time = Box<TimeInterval>(100)
        let pipeline = FramePipeline(sink: FakeFrameSink()) { time.value }
        let captured = Box<[CapturedFrame?]>([])
        pipeline.captureFrame(timeout: 1) { frame in captured.update { $0.append(frame) } }
        pipeline.push(VideoFrame(pixelBuffer: try checkerFrame()))
        pipeline.waitUntilIdle()
        pipeline.tick()
        #expect(captured.value.isEmpty)
        time.update { $0 += 1.1 }
        pipeline.push(VideoFrame(pixelBuffer: try checkerFrame()))
        pipeline.waitUntilIdle()
        #expect(captured.value.count == 1)
        #expect(captured.value.first??.frame.personMask == nil)

        pipeline.captureFrame { frame in captured.update { $0.append(frame) } }
        time.update { $0 += 1 }
        pipeline.tick()
        #expect(captured.value.count == 2)
        #expect(captured.value.last.map { $0 == nil } == true)
    }

    /// Превью: слева кадр как сейчас, справа — с новым эффектом; рисованный кадр годится, когда камеры нет.
    @Test func previewShowsBothSides() throws {
        let card = try #require(CapturedFrame.testCard())
        let preview = try #require(EffectPreview.make(try WhiteFormat.effect(area: .person), on: card))
        #expect(preview.original.width == EffectPreview.width && preview.original.height == EffectPreview.height)
        let original = try Self.pixel(preview.original, 240, 180), result = try Self.pixel(preview.result, 240, 180)
        #expect(original[2] < 200)
        #expect(result.prefix(3).allSatisfy { $0 > 250 })
        // Фон не изменился.
        #expect(try Self.pixel(preview.original, 20, 200) == Self.pixel(preview.result, 20, 200))
    }

    /// [r, g, b, a] пикселя; y сверху.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, 0]
        let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return bytes
    }
}
