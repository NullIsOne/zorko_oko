import CoreGraphics
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

@Suite struct FramePipelineTests {
    @Test func frameGoesToSinkInOutputFormat() throws {
        let sink = FakeFrameSink()
        let pipeline = FramePipeline(sink: sink)
        pipeline.push(VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480)))
        pipeline.waitUntilIdle()
        #expect(sink.sentSizes == [CGSize(width: 1920, height: 1080)])
    }

    @Test func unsupportedFormatFallsBackToSinkDefault() {
        let pipeline = FramePipeline(sink: FakeFrameSink(formats: [.hd1080]))
        pipeline.outputFormat = .vga
        #expect(pipeline.outputFormat == .hd1080)
    }

    @Test func placeholderWhenSourceStopsSendingFrames() throws {
        let sink = FakeFrameSink()
        let time = Box<TimeInterval>(100)
        let pipeline = FramePipeline(sink: sink) { time.value }
        pipeline.setPlaceholder(.init(title: "Kinect не подключён", subtitle: "—"))
        pipeline.push(VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480)))
        pipeline.waitUntilIdle()
        // Кадр только что пришёл: заглушку не шлём.
        pipeline.tick(now: 100.1)
        #expect(sink.sentSizes.count == 1)
        // Секунда без кадров: идёт заглушка в формате выхода.
        pipeline.tick(now: 101)
        #expect(sink.sentSizes.count == 2)
        #expect(sink.sentSizes.last == CGSize(width: 1920, height: 1080))
    }

    @Test func noPlaceholderWhileSourceRuns() {
        let sink = FakeFrameSink()
        let pipeline = FramePipeline(sink: sink)
        pipeline.setPlaceholder(nil)
        pipeline.tick(now: ProcessInfo.processInfo.systemUptime + 5)
        #expect(sink.sentSizes.isEmpty)
    }

    /// Время подставное: частота и превью не зависят от скорости машины (на загруженном раннере CI
    /// реальные 3 кадра могли разъехаться так, что fps и выход считались неверно).
    @Test func previewAndStats() throws {
        let time = Box<TimeInterval>(100)
        let pipeline = FramePipeline(sink: FakeFrameSink()) { time.value }
        let previews = Box<[CGSize]>([])
        let stats = Box<[FramePipeline.Stats]>([])
        pipeline.onPreview = { image in
            previews.update { $0.append(CGSize(width: image.width, height: image.height)) }
        }
        pipeline.onStats = { value in
            stats.update { $0.append(value) }
        }
        let frame = try SyntheticFrames.bars(width: 640, height: 480)
        // Три кадра за 30 мс.
        for _ in 0 ..< 3 {
            pipeline.push(VideoFrame(pixelBuffer: frame))
            pipeline.waitUntilIdle()
            time.update { $0 += 0.01 }
        }
        pipeline.tick()
        // Превью не чаще 10 раз в секунду: из трёх кадров подряд — одно.
        #expect(previews.value == [CGSize(width: FramePipeline.previewWidth, height: FramePipeline.previewHeight)])
        #expect(stats.value.last == FramePipeline.Stats(fps: 3, inputWidth: 640, inputHeight: 480, outputFps: 3))
        // Через 0,1 с — следующее превью; через секунду без кадров частота — ноль.
        time.update { $0 += 0.1 }
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        #expect(previews.value.count == 2)
        pipeline.tick(now: time.value + 1.5)
        #expect(stats.value.last == FramePipeline.Stats(fps: 0, inputWidth: 640, inputHeight: 480, outputFps: 0))
    }

    /// Зеркальное превью: картинка превью отражена (светлая левая половина кадра — справа в превью), а кадр
    /// в камеру байт в байт тот же, что без отражения.
    @Test func mirroredPreviewKeepsOutput() throws {
        let frame = try SyntheticFrames.make(width: 640, height: 360) { x, _ in x < 320 ? (250, 250, 250) : (0, 0, 0) }
        var outputs: [Data] = []
        var previews: [CGImage] = []
        for mirrored in [false, true] {
            let sink = FakeFrameSink(formats: [.hd720])
            let pipeline = FramePipeline(sink: sink)
            pipeline.outputFormat = .hd720
            pipeline.mirrorsPreview = mirrored
            let preview = Box<CGImage?>(nil)
            pipeline.onPreview = { image in preview.value = image }
            pipeline.push(VideoFrame(pixelBuffer: frame))
            pipeline.waitUntilIdle()
            outputs.append(try Self.bytes(#require(sink.lastBuffer)))
            previews.append(try #require(preview.value))
        }
        #expect(outputs[0] == outputs[1])
        #expect(try Self.brightness(previews[0], x: 60) > 200 && Self.brightness(previews[0], x: 420) < 50)
        #expect(try Self.brightness(previews[1], x: 60) < 50 && Self.brightness(previews[1], x: 420) > 200)
    }

    /// Зеркальное превью с реакцией: кадр выхода тот же; цифра в превью — на отражённом месте и читается как
    /// обычно (совпадает с цифрой обычного превью сдвигом, а не отражением).
    @Test func mirroredPreviewKeepsReactionsReadable() throws {
        let frame = try SyntheticFrames.make(width: 640, height: 360) { _, _ in (0, 0, 0) }
        var outputs: [Data] = []
        var previews: [CGImage] = []
        for mirrored in [false, true] {
            let time = Box<TimeInterval>(0)
            let reactions = ReactionRenderer(clock: { time.value })
            reactions.trigger(.number(7), at: CGPoint(x: 0.25, y: 0.5))
            time.value = 0.5
            let sink = FakeFrameSink(formats: [.hd720])
            let pipeline = FramePipeline(sink: sink, reactions: reactions)
            pipeline.outputFormat = .hd720
            pipeline.mirrorsPreview = mirrored
            let preview = Box<CGImage?>(nil)
            pipeline.onPreview = { image in preview.value = image }
            pipeline.push(VideoFrame(pixelBuffer: frame))
            pipeline.waitUntilIdle()
            outputs.append(try Self.bytes(#require(sink.lastBuffer)))
            previews.append(try #require(preview.value))
        }
        #expect(outputs[0] == outputs[1])
        let plain = try Self.green(previews[0]), flipped = try Self.green(previews[1])
        // Цифра у 0,25 ширины: в превью 480×270 — около x = 120, в зеркальном — около x = 360.
        var lit = 0, shifted = 0, reflected = 0
        for y in 60 ..< 210 {
            for x in 40 ..< 200 {
                let value = plain(x, y)
                lit += value > 128 ? 1 : 0
                shifted += abs(value - flipped(x + 240, y))
                reflected += abs(value - flipped(479 - x, y))
            }
        }
        #expect(lit > 300)
        #expect(shifted * 3 < reflected)
    }

    /// Зелёный канал пикселя картинки превью.
    static func green(_ image: CGImage) throws -> (Int, Int) -> Int {
        let data = try #require(image.dataProvider?.data as Data?)
        let row = image.bytesPerRow
        return { x, y in Int(data[y * row + x * 4 + 1]) }
    }

    /// Пиксели кадра без отступов в конце строк.
    static func bytes(_ buffer: CVPixelBuffer) throws -> Data {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let row = CVPixelBufferGetWidth(buffer) * 4, stride = CVPixelBufferGetBytesPerRow(buffer)
        var data = Data()
        for y in 0 ..< CVPixelBufferGetHeight(buffer) {
            data.append(Data(bytes: base + y * stride, count: row))
        }
        return data
    }

    /// Яркость пикселя картинки превью в середине по высоте.
    static func brightness(_ image: CGImage, x: Int) throws -> Int {
        let data = try #require(image.dataProvider?.data as Data?)
        let offset = image.height / 2 * image.bytesPerRow + x * 4
        return Int(data[offset + 1])
    }

    /// Превью никто не видит (панель и окно «Эффекты» закрыты) — не собираем; открыли — снова идёт.
    @Test func previewOnlyWhenWanted() throws {
        let pipeline = FramePipeline(sink: FakeFrameSink())
        let previews = Box<Int>(0)
        pipeline.onPreview = { _ in previews.update { $0 += 1 } }
        let frame = try SyntheticFrames.bars(width: 640, height: 480)
        pipeline.wantsPreview = false
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        #expect(previews.value == 0)
        pipeline.wantsPreview = true
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        #expect(previews.value == 1)
    }

    @Test func connectsToSinkOnTick() {
        let sink = FakeFrameSink()
        let pipeline = FramePipeline(sink: sink)
        let connections = Box<[Bool]>([])
        pipeline.onSinkConnection = { connected in
            connections.update { $0.append(connected) }
        }
        pipeline.tick(now: 100)
        #expect(sink.isConnected)
        #expect(connections.value == [true])
    }
}

@Suite struct PipelineEffectsTests {
    /// Анализатор, который запоминает требования, с которыми его позвали.
    final class RecordingAnalyzer: FrameAnalyzer, @unchecked Sendable {
        let requirements = Box<[FrameRequirements]>([])

        func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
            self.requirements.update { $0.append(requirements) }
            return frame
        }
    }

    /// Без эффектов распознаванию ничего не нужно, с эффектом на вебке — маска людей.
    @Test func requirementsReachAnalyzer() throws {
        let analyzer = RecordingAnalyzer()
        let pipeline = FramePipeline(sink: FakeFrameSink(), analyzer: analyzer)
        let frame = try SyntheticFrames.bars(width: 64, height: 48)
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        var settings = EffectSettings()
        settings.background = .blur
        pipeline.effectsConfiguration = EffectsConfiguration(settings: settings)
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        #expect(analyzer.requirements.value == [[], [.personMask]])
    }

    /// Анализатор с лицом: рот внизу посередине, требования запоминает.
    final class FaceAnalyzer: FrameAnalyzer, @unchecked Sendable {
        let requirements = Box<[FrameRequirements]>([])

        func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
            self.requirements.update { $0.append(requirements) }
            var result = frame
            result.face = FaceFeatures(leftEye: [], rightEye: [],
                                       lips: [CGPoint(x: 0.45, y: 0.3), CGPoint(x: 0.55, y: 0.3)])
            return result
        }
    }

    /// «Буквы изо рта»: пока субтитры слушают, анализатор просит ориентиры лица, а рот приходит в долях кадра
    /// выхода; выключили — ориентиры не нужны и рта нет.
    @Test func subtitlesAskForMouth() throws {
        let analyzer = FaceAnalyzer()
        let subtitles = SubtitleRenderer()
        let pipeline = FramePipeline(sink: FakeFrameSink(formats: [.hd720]), analyzer: analyzer, subtitles: subtitles)
        let frame = try SyntheticFrames.bars(width: 64, height: 36)
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        #expect(subtitles.mouth == nil)
        subtitles.isListening = true
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        let mouth = try #require(subtitles.mouth)
        #expect(abs(mouth.x - 0.5) < 1e-6 && abs(mouth.y - 0.3) < 1e-6)
        subtitles.style.lettersFromMouth = false
        pipeline.push(VideoFrame(pixelBuffer: frame))
        pipeline.waitUntilIdle()
        #expect(subtitles.mouth == nil)
        #expect(analyzer.requirements.value == [[], [.faceLandmarks], []])
    }

    /// Смена источника жестом: кадр гаснет за 0,3 с до чёрного и так же возвращается.
    @Test func dimmedSwitch() throws {
        let sink = FakeFrameSink()
        let time = Box<TimeInterval>(100)
        let pipeline = FramePipeline(sink: sink) { time.value }
        func center() throws -> [UInt8] {
            pipeline.push(VideoFrame(pixelBuffer: try SyntheticFrames.make(width: 64, height: 48) { _, _ in (200, 200, 200) }))
            pipeline.waitUntilIdle()
            return try SyntheticFrames.pixel(try #require(sink.lastBuffer), 960, 540)
        }
        let live = try center()
        #expect(live[0] > 190)
        pipeline.setDimmed(true)
        time.value = 100.15
        let half = try center()
        #expect(half[0] > 70 && half[0] < 130)
        time.value = 100.4
        #expect(try center() == [0, 0, 0])
        pipeline.setDimmed(false)
        time.value = 100.8
        #expect(try center() == live)
    }

    /// Если обработка не успевает, промежуточные кадры пропускаются, а последний доходит до камеры.
    @Test func latestFrameWins() throws {
        let sink = FakeFrameSink()
        let pipeline = FramePipeline(sink: sink)
        let frame = try SyntheticFrames.bars(width: 640, height: 480)
        for _ in 0 ..< 20 {
            pipeline.push(VideoFrame(pixelBuffer: frame))
        }
        pipeline.waitUntilIdle()
        pipeline.waitUntilIdle()
        #expect(!sink.sentSizes.isEmpty)
        #expect(sink.sentSizes.count <= 20)
    }
}
