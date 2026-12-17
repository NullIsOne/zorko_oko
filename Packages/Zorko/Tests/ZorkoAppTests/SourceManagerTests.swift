import Foundation
import Testing
import ZorkoCore
import ZorkoInput
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Вместо конвейера: запоминает кадры и заглушки.
final class FakeSourceOutput: SourceOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var placeholders: [FramePipeline.Placeholder?] = []

    var frameCount: Int { lock.withLock { frames } }
    var lastPlaceholder: FramePipeline.Placeholder?? { lock.withLock { placeholders.last } }

    func push(_: VideoFrame) {
        lock.withLock { frames += 1 }
    }

    func setPlaceholder(_ placeholder: FramePipeline.Placeholder?) {
        lock.withLock { placeholders.append(placeholder) }
    }
}

@MainActor
final class SourceManagerFixture {
    let settings = SettingsStore(defaults: makeTestDefaults())
    let kinect = FakeKinect()
    let output = FakeSourceOutput()
    private(set) var cameras: [String: FakeVideoSource] = [:]
    var cameraList = [CameraInfo(id: "cam-1", name: "GENERAL WEBCAM", modelID: "UVC", manufacturer: "Unknown")]

    lazy var manager = SourceManager(
        settings: settings, kinect: kinect, output: output,
        makeCamera: { [unowned self] id in
            let camera = FakeVideoSource()
            cameras[id] = camera
            return camera
        },
        listCameras: { [unowned self] in cameraList }
    )
}

@MainActor
@Suite struct SourceManagerTests {
    @Test func startsKinectByDefault() async {
        let fixture = SourceManagerFixture()
        fixture.manager.start()
        #expect(fixture.kinect.calls == [.start])
        #expect(fixture.manager.cameras.map(\.id) == ["cam-1"])
        // Пока кадров нет — заглушка «Источник выключен» до первого состояния от источника.
        #expect(fixture.output.lastPlaceholder??.title == "Источник выключен")

        fixture.kinect.emit(.starting(attempt: 1))
        #expect(await eventually { fixture.manager.state == .starting(attempt: 1) })
        #expect(fixture.output.lastPlaceholder??.title == "Kinect: запуск…")

        fixture.kinect.emit(.running)
        #expect(await eventually { fixture.manager.state == .running })
        #expect(fixture.output.lastPlaceholder == .some(nil))
        #expect(fixture.manager.isKinectRunning)
    }

    @Test func switchToCameraStopsKinectAndSavesSelection() async {
        let fixture = SourceManagerFixture()
        fixture.manager.start()
        fixture.manager.selection = .camera(id: "cam-1")
        #expect(fixture.kinect.calls == [.start, .stop])
        #expect(fixture.cameras["cam-1"]?.calls == [.start])
        #expect(fixture.settings.selection == .camera(id: "cam-1"))
        #expect(fixture.manager.selectedName == "GENERAL WEBCAM")

        // Тот же выбор повторно ничего не перезапускает.
        fixture.manager.selection = .camera(id: "cam-1")
        #expect(fixture.cameras["cam-1"]?.calls == [.start])
    }

    @Test func framesGoToOutput() throws {
        let fixture = SourceManagerFixture()
        fixture.manager.start()
        fixture.kinect.emit(VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48)))
        #expect(fixture.output.frameCount == 1)
    }

    /// Гонка 0.1: Kinect → вебка → Kinect быстро. Тот же Kinect останавливается и запускается заново,
    /// а запоздавшие состояния вебки и прежнего запуска не перебивают текущее.
    @Test func quickKinectCameraKinectIgnoresStaleStates() async {
        let fixture = SourceManagerFixture()
        fixture.manager.start()
        fixture.manager.selection = .camera(id: "cam-1")
        let camera = fixture.cameras["cam-1"]
        fixture.manager.selection = .kinect
        #expect(fixture.kinect.calls == [.start, .stop, .start])
        #expect(camera?.calls == [.start, .stop])

        camera?.emit(.running)
        fixture.kinect.emit(.starting(attempt: 2))
        #expect(await eventually { fixture.manager.state == .starting(attempt: 2) })
        // Состояние от вебки пришло раньше, но к текущему источнику не относится.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(fixture.manager.state == .starting(attempt: 2))
        #expect(fixture.output.lastPlaceholder??.title == "Kinect: запуск…")
    }

    /// Повторы и ожидание устройства показываются в статусе и заглушке.
    @Test func retriesAndWaitingForDevice() async {
        let fixture = SourceManagerFixture()
        fixture.manager.start()
        fixture.kinect.emit(.waitingForDevice)
        #expect(await eventually { fixture.manager.state == .waitingForDevice })
        #expect(fixture.output.lastPlaceholder??.title == "Kinect не подключён")
        #expect(SourceManager.statusText(.starting(attempt: 3), fps: 0) == "Запуск, попытка 3…")
        #expect(SourceManager.statusText(.starting(attempt: 1), fps: 0) == "Запуск…")
        #expect(SourceManager.statusText(.running, fps: 29.6) == "Кадры идут, 30 к/с")
        #expect(SourceManager.statusText(.waitingForDevice, fps: 0) == "Ждём устройство")
    }

    @Test func missingCamera() {
        let fixture = SourceManagerFixture()
        fixture.settings.selection = .camera(id: "gone")
        fixture.manager.start()
        #expect(fixture.manager.selectedCameraMissing)
        #expect(fixture.manager.selectedName == "Отключённая камера")
    }

    @Test func shutdownWaitsForKinect() {
        let fixture = SourceManagerFixture()
        fixture.manager.start()
        fixture.manager.shutdown()
        #expect(fixture.kinect.calls == [.start, .stop, .stopAndWait])
    }
}
