import AVFoundation
import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoInput
import ZorkoTestSupport
import ZvonkoKit
@testable import ZorkoApp
@testable import ZorkoProcessing

@MainActor
@Suite struct AppContainerTests {
    func makeContainer(kinect: FakeKinect, sink: FakeFrameSink) -> AppContainer {
        AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                     sink: sink,
                     kinectDevice: kinect,
                     makeCamera: { _ in FakeVideoSource() },
                     listCameras: { [] },
                     audio: makeTestAudio(),
                     analyzer: nil)
    }

    /// Конвейер целиком без приложения: кадр Kinect 640×480 → камера 1920×1080.
    @Test func kinectFrameReachesCamera() async throws {
        let kinect = FakeKinect()
        let sink = FakeFrameSink()
        let container = makeContainer(kinect: kinect, sink: sink)
        container.start()
        defer { container.shutdown() }
        #expect(container.output.outputFormat == .hd1080)

        kinect.emit(.running)
        kinect.emit(VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480)))
        #expect(await eventually { sink.sentSizes.contains(CGSize(width: 1920, height: 1080)) })
    }

    /// Kinect отдаёт кадры, а занятость камеры через мост определить нельзя → светодиод мигает красным.
    @Test func runningKinectTurnsIndicatorOn() async {
        let kinect = FakeKinect()
        let container = makeContainer(kinect: kinect, sink: FakeFrameSink())
        container.start()
        defer { container.shutdown() }
        kinect.emit(.running)
        #expect(await eventually { kinect.indicator == .recording })

        container.sources.selection = .camera(id: "cam")
        #expect(await eventually { kinect.indicator == .idle })
    }

    /// Микрофон «как камера»: Kinect в панели → микрофоны Kinect, вебка → системный микрофон.
    @Test func audioFollowsCamera() {
        let container = makeContainer(kinect: FakeKinect(), sink: FakeFrameSink())
        container.start()
        defer { container.shutdown() }
        #expect(container.audio.sources.resolved == .kinect)

        container.sources.selection = .camera(id: "cam")
        #expect(container.audio.sources.resolved == .system(deviceID: nil))

        // Выбранный вручную микрофон камеру не слушает.
        container.audio.sources.selection = .device(id: "builtin")
        container.sources.selection = .kinect
        #expect(container.audio.sources.resolved == .system(deviceID: "builtin"))
    }

    /// Выбор микрофона хранится вместе с остальными настройками приложения.
    @Test func audioSettingsShareDefaults() {
        let defaults = makeTestDefaults()
        SettingsStore(defaults: defaults).audio.source = .systemDefault
        #expect(SettingsStore(defaults: defaults).audio.source == .systemDefault)
    }

    @Test func permissionStatusFromInjectedReader() {
        final class Status {
            var value = AVAuthorizationStatus.notDetermined
        }
        let status = Status()
        let permissions = PermissionsService(readCameraStatus: { status.value })
        #expect(!permissions.isCameraGranted)
        status.value = .denied
        permissions.refresh()
        #expect(permissions.isCameraDenied)
    }
}

@Suite struct OutputStatusTests {
    /// Регрессия 17.12: панель показывала к/с источника (30), хотя в камеру уходило 11. Статус вывода
    /// берёт к/с после обработки и пишет, что кадры теряются.
    @Test func usesOutputFpsNotInputFps() {
        let slow = FramePipeline.Stats(fps: 30, inputWidth: 640, inputHeight: 480, outputFps: 11, droppedFps: 19)
        #expect(OutputController.connectedStatusText(slow) == "Кадры уходят в камеру, 11 к/с (теряются)")
        let smooth = FramePipeline.Stats(fps: 30, inputWidth: 640, inputHeight: 480, outputFps: 30)
        #expect(OutputController.connectedStatusText(smooth) == "Кадры уходят в камеру, 30 к/с")
        // Источник молчит, в камеру идёт заглушка.
        #expect(OutputController.connectedStatusText(FramePipeline.Stats(fps: 0, inputWidth: 0, inputHeight: 0))
            == "Камера подключена")
    }

    /// Пропущенные кадры считаются в статистике конвейера.
    @Test func pipelineCountsDroppedFrames() throws {
        let pipeline = FramePipeline(sink: FakeFrameSink())
        let stats = StatsBox()
        pipeline.onStats = { value in
            stats.set(value)
        }
        let frame = try SyntheticFrames.bars(width: 640, height: 480)
        for _ in 0 ..< 30 {
            pipeline.push(VideoFrame(pixelBuffer: frame))
        }
        pipeline.waitUntilIdle()
        pipeline.waitUntilIdle()
        pipeline.tick()
        let value = try #require(stats.value)
        #expect(value.fps == 30)
        #expect(value.outputFps + value.droppedFps == 30)
    }
}

final class StatsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: FramePipeline.Stats?

    var value: FramePipeline.Stats? { lock.withLock { stored } }

    func set(_ value: FramePipeline.Stats) {
        lock.withLock { stored = value }
    }
}
