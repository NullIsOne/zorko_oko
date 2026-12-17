import CoreGraphics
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
        #expect(sink.sentSizes == [CGSize(width: 1920, height: 1080)])
    }

    @Test func unsupportedFormatFallsBackToSinkDefault() {
        let pipeline = FramePipeline(sink: FakeFrameSink(formats: [.hd1080]))
        pipeline.outputFormat = .vga
        #expect(pipeline.outputFormat == .hd1080)
    }

    @Test func placeholderWhenSourceStopsSendingFrames() throws {
        let sink = FakeFrameSink()
        let pipeline = FramePipeline(sink: sink)
        pipeline.setPlaceholder(.init(title: "Kinect не подключён", subtitle: "—"))
        let now = ProcessInfo.processInfo.systemUptime
        pipeline.push(VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480)))
        // Кадр только что пришёл: заглушку не шлём.
        pipeline.tick(now: now + 0.1)
        #expect(sink.sentSizes.count == 1)
        // Полсекунды без кадров: идёт заглушка в формате выхода.
        pipeline.tick(now: now + 1)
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

    @Test func previewAndStats() throws {
        let pipeline = FramePipeline(sink: FakeFrameSink())
        let previews = Box<[CGSize]>([])
        let stats = Box<[FramePipeline.Stats]>([])
        pipeline.onPreview = { image in
            previews.update { $0.append(CGSize(width: image.width, height: image.height)) }
        }
        pipeline.onStats = { value in
            stats.update { $0.append(value) }
        }
        let frame = try SyntheticFrames.bars(width: 640, height: 480)
        for _ in 0 ..< 3 {
            pipeline.push(VideoFrame(pixelBuffer: frame))
        }
        pipeline.tick()
        // Превью не чаще 10 раз в секунду: из трёх кадров подряд — одно.
        #expect(previews.value == [CGSize(width: FramePipeline.previewWidth, height: FramePipeline.previewHeight)])
        #expect(stats.value.last == FramePipeline.Stats(fps: 3, inputWidth: 640, inputHeight: 480))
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

/// Потокобезопасная ячейка для значений из колбэков конвейера.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value { lock.withLock { stored } }

    func update(_ change: (inout Value) -> Void) {
        lock.withLock { change(&stored) }
    }
}
