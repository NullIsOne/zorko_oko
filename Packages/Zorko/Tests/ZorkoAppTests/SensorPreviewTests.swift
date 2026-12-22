import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Кадр Kinect-датчика для врезки «Скелета»: только пока врезка показана, уменьшенный до ширины врезки,
/// не чаще раза в `SensorPreview.interval`.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SensorPreviewTests {
    @Test func onlyWhenWanted() async throws {
        let time = Box<TimeInterval>(10)
        let preview = SensorPreview { time.value }
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480))
        preview.offer(frame)
        #expect(!(await eventually(timeout: 0.3) { preview.image != nil }))

        preview.isWanted = true
        preview.offer(frame)
        #expect(await eventually { preview.image != nil })
        #expect(preview.image?.width == SensorPreview.width)
        #expect(preview.image?.height == SensorPreview.width * 3 / 4)

        preview.isWanted = false
        #expect(preview.image == nil)
        // Сразу после прошлого кадра — рано, через интервал — снова кадр.
        preview.isWanted = true
        preview.offer(frame)
        #expect(!(await eventually(timeout: 0.3) { preview.image != nil }))
        time.value += SensorPreview.interval + 0.01
        preview.offer(frame)
        #expect(await eventually { preview.image != nil })
    }

    /// Датчик теряет Kinect при вебке — в окне подсказка про USB вместо обычной «руки видит Kinect»; «Скелет»
    /// при вебке — во врезке на кадре Kinect, на Kinect — поверх превью.
    @Test func windowShowsInsetAndUSBHint() async {
        let fixture = SourceManagerFixture()
        fixture.settings.selection = .camera(id: "cam-1")
        fixture.manager.start()
        fixture.manager.kinectSensorWanted = true
        let gestures = GesturesFixture()
        let viewModel = GesturesViewModel(gestures: gestures.gestures, effects: gestures.effects.effects,
                                          output: OutputController(pipeline: FramePipeline(sink: FakeFrameSink()),
                                                                   settings: gestures.effects.store),
                                          sources: fixture.manager, sensor: SensorPreview())
        gestures.effects.effects.sourceChanged(hasDepth: false, isInfrared: false)
        #expect(viewModel.hint == GesturesViewModel.webcamHint)
        fixture.kinect.emit(.running)
        fixture.kinect.emit(.starting(attempt: 1))
        #expect(await eventually { viewModel.hint == GesturesViewModel.usbHint })
        #expect(!viewModel.showsSensorInset)
        viewModel.showsSkeleton = true
        #expect(viewModel.showsSensorInset)
        gestures.effects.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(!viewModel.showsSensorInset)
        #expect(viewModel.hint == nil)
    }
}
