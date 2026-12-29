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
            // Лица нет: мимику дольше полусекунды не ждём.
            time.update { $0 += FramePipeline.rigTimeout }
            #expect(captured.value.count == (index == 1 ? 0 : 1))
        }
        let frame = try #require(captured.value.compactMap { $0 }.first).frame
        #expect(frame.personMask != nil)
        #expect(frame.pixelBuffer !== source)
        #expect(try SyntheticFrames.pixel(frame.pixelBuffer, 30, 28) == SyntheticFrames.pixel(source, 30, 28))
        #expect(analyzer.requirements == [[.personMask, .avatarRig], [.personMask, .avatarRig], []])
    }

    /// Мимика есть — в снимке она уже без плавного появления; лица нет — превью всё равно показывает аватар.
    @Test func captureKeepsRig() throws {
        var frame = VideoFrame(pixelBuffer: try checkerFrame())
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), mouthOpen: 0.7, opacity: 0.3)
        let captured = try #require(CapturedFrame(copying: frame, configuration: EffectsConfiguration()))
        #expect(captured.frame.avatarRig?.mouthOpen == 0.7 && captured.frame.avatarRig?.opacity == 1)

        let card = try #require(CapturedFrame.testCard())
        let preview = try #require(EffectPreview.make(try WhiteFormat.effect(needs: .avatarRig), on: card))
        #expect(try Self.pixel(preview.result, 240, 135).prefix(3).allSatisfy { $0 > 250 })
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

    /// Кадр-образец читается обратно без изменения пикселей, маски и глубины.
    @Test func sampleRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try SyntheticFrames.make(width: 64, height: 48) { x, y in (UInt8(x * 4), UInt8(y * 5), 77) }
        let frame = VideoFrame(pixelBuffer: source, depth: syntheticDepth(), personMask: personMask())
        let captured = CapturedFrame(frame: frame, configuration: EffectsConfiguration(sourceHasDepth: true, isInfrared: true))
        let loaded = try EffectFrameSample.load(try EffectFrameSample.save(captured, to: folder))
        #expect(loaded.configuration.sourceHasDepth && loaded.configuration.isInfrared)
        #expect(loaded.frame.depth == frame.depth)
        #expect(try Mask8(buffer: #require(loaded.frame.personMask)) == Mask8(buffer: #require(frame.personMask)))
        for (x, y) in [(0, 0), (63, 47), (20, 11), (40, 30)] {
            #expect(try SyntheticFrames.pixel(loaded.frame.pixelBuffer, x, y) == SyntheticFrames.pixel(source, x, y))
        }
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

@Suite struct EffectTimesTests {
    /// Замер — раз в 15 кадров и только по просьбе; недоступный эффект не меряется, кадр в камеру не меняется.
    @Test func measuresEachEffect() throws {
        let sink = FakeFrameSink()
        let pipeline = FramePipeline(sink: sink)
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([try WhiteFormat.effect(), try WhiteFormat.effect(needs: .depth),
                                                         try WhiteFormat.effect(area: .person)])
        pipeline.effectsConfiguration = configuration
        let times = Box<[FramePipeline.EffectTimes]>([])
        pipeline.onEffectTimes = { value in times.update { $0.append(value) } }
        let frame = VideoFrame(pixelBuffer: try checkerFrame(), personMask: personMask())
        func push(_ count: Int) {
            for _ in 0 ..< count {
                pipeline.push(frame)
                pipeline.waitUntilIdle()
            }
        }
        push(FramePipeline.measureInterval)
        #expect(times.value.isEmpty)
        pipeline.measuresEffects = true
        push(FramePipeline.measureInterval)
        #expect(times.value.count == 1)
        let measured = try #require(times.value.first)
        #expect(measured.effects.count == 2)
        #expect(measured.effects.allSatisfy { $0.duration > 0 })
        #expect(measured.frame > 0)
        #expect(try SyntheticFrames.pixel(try #require(sink.lastBuffer), 960, 540) == [255, 255, 255])
    }

    /// Мимика для отладки идёт с частотой превью и только по просьбе.
    @Test func reportsRig() throws {
        let time = Box<TimeInterval>(100)
        let pipeline = FramePipeline(sink: FakeFrameSink()) { time.value }
        let rigs = Box<[AvatarRig?]>([])
        pipeline.onPreview = { _ in }
        pipeline.wantsPreview = true
        pipeline.onAvatarRig = { rig in rigs.update { $0.append(rig) } }
        var frame = VideoFrame(pixelBuffer: try checkerFrame())
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), mouthOpen: 0.7)
        for measures in [false, true] {
            pipeline.measuresEffects = measures
            time.update { $0 += 1 }
            pipeline.push(frame)
            pipeline.waitUntilIdle()
            #expect(rigs.value.count == (measures ? 1 : 0))
        }
        #expect(rigs.value.first??.mouthOpen == 0.7)
    }
}
