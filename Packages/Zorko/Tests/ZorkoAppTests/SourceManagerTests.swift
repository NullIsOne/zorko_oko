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
    private var dims: [Bool] = []

    var frameCount: Int { lock.withLock { frames } }
    var dimmed: [Bool] { lock.withLock { dims } }
    var lastPlaceholder: FramePipeline.Placeholder?? { lock.withLock { placeholders.last } }

    func push(_: VideoFrame) {
        lock.withLock { frames += 1 }
    }

    func setPlaceholder(_ placeholder: FramePipeline.Placeholder?) {
        lock.withLock { placeholders.append(placeholder) }
    }

    func setDimmed(_ dimmed: Bool) {
        lock.withLock { dims.append(dimmed) }
    }
}

@MainActor
final class SourceManagerFixture {
    let settings = SettingsStore(defaults: makeTestDefaults())
    let kinect = FakeKinect()
    let output = FakeSourceOutput()
    private(set) var cameras: [String: FakeVideoSource] = [:]
    var cameraList = [CameraInfo(id: "cam-1", name: "GENERAL WEBCAM", modelID: "UVC", manufacturer: "Unknown")]
    /// Отложенные действия (смена после затемнения) — выполняются вызовом `runScheduled`.
    private(set) var scheduled: [@MainActor () -> Void] = []

    func runScheduled() {
        let actions = scheduled
        scheduled = []
        actions.forEach { $0() }
    }

    lazy var manager = SourceManager(
        settings: settings, kinect: kinect, output: output,
        makeCamera: { [unowned self] id in
            let camera = FakeVideoSource()
            cameras[id] = camera
            return camera
        },
        listCameras: { [unowned self] in cameraList },
        schedule: { [unowned self] _, action in scheduled.append(action) }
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

    /// Смена жестом по кругу: Kinect → вебки → Kinect, назад — с конца. Кадр гаснет, источник меняется после
    /// затемнения, новый появляется из темноты, когда даст кадры; пока смена идёт, новый жест её не перебивает.
    @Test func gestureSwitchCyclesThroughSources() async {
        let fixture = SourceManagerFixture()
        fixture.cameraList.append(CameraInfo(id: "cam-2", name: "Studio", modelID: "UVC", manufacturer: "Unknown"))
        fixture.manager.start()
        #expect(fixture.manager.switchOrder == [.kinect, .camera(id: "cam-1"), .camera(id: "cam-2")])

        fixture.manager.switchSource(by: 1)
        #expect(fixture.output.dimmed == [true])
        #expect(fixture.manager.selection == .kinect)
        fixture.manager.switchSource(by: 1)
        fixture.runScheduled()
        #expect(fixture.manager.selection == .camera(id: "cam-1"))
        fixture.cameras["cam-1"]?.emit(.running)
        #expect(await eventually { fixture.output.dimmed == [true, false] })

        fixture.manager.switchSource(by: 1)
        fixture.runScheduled()
        #expect(fixture.manager.selection == .camera(id: "cam-2"))
        fixture.cameras["cam-2"]?.emit(.running)
        #expect(await eventually { fixture.output.dimmed.last == false })
        fixture.manager.switchSource(by: 1)
        fixture.runScheduled()
        #expect(fixture.manager.selection == .kinect)
        fixture.kinect.emit(.running)
        #expect(await eventually { fixture.output.dimmed.last == false })
        fixture.manager.switchSource(by: -1)
        fixture.runScheduled()
        #expect(fixture.manager.selection == .camera(id: "cam-2"))
        #expect(fixture.settings.selection == .camera(id: "cam-2"))
    }

    /// Жесты включены, а в звонок идёт вебка — Kinect работает датчиком: его кадры уходят в `onSensorFrame`,
    /// не в звонок. Выбрали Kinect — он источник (датчик отпущен); жесты выключили — датчик остановлен.
    @Test func kinectSensorWhileCameraSelected() throws {
        let fixture = SourceManagerFixture()
        let sensed = Box<Int>(0)
        fixture.settings.selection = .camera(id: "cam-1")
        fixture.manager.onSensorFrame = { _ in sensed.value += 1 }
        fixture.manager.start()
        #expect(fixture.kinect.calls.isEmpty)
        fixture.manager.kinectSensorWanted = true
        #expect(fixture.manager.isKinectSensing)
        #expect(fixture.kinect.calls == [.start])
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        fixture.kinect.emit(frame)
        #expect(sensed.value == 1)
        #expect(fixture.output.frameCount == 0)

        // Датчик → источник: устройство не останавливается, кадры просто идут в звонок.
        fixture.manager.selection = .kinect
        #expect(!fixture.manager.isKinectSensing)
        #expect(fixture.kinect.calls == [.start, .start])
        fixture.kinect.emit(frame)
        #expect(sensed.value == 1)
        #expect(fixture.output.frameCount == 1)

        fixture.manager.selection = .camera(id: "cam-1")
        #expect(fixture.manager.isKinectSensing)
        #expect(fixture.kinect.calls == [.start, .start, .start])
        fixture.kinect.emit(frame)
        #expect(sensed.value == 2)
        #expect(fixture.output.frameCount == 1)
        fixture.manager.kinectSensorWanted = false
        #expect(!fixture.manager.isKinectSensing)
        #expect(fixture.kinect.calls.last == .stop)
    }

    /// Kinect → вебка → Kinect при включённых жестах: Kinect ни разу не останавливается (не закрывается и не
    /// открывается заново), меняется только, куда идут его кадры. Без жестов Kinect при вебке отпускается.
    @Test func kinectStaysOpenBetweenSourceAndSensor() throws {
        let fixture = SourceManagerFixture()
        let sensed = Box<Int>(0)
        fixture.manager.onSensorFrame = { _ in sensed.value += 1 }
        fixture.manager.kinectSensorWanted = true
        fixture.manager.start()
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        fixture.kinect.emit(frame)
        fixture.manager.selection = .camera(id: "cam-1")
        fixture.kinect.emit(frame)
        fixture.manager.selection = .kinect
        fixture.kinect.emit(frame)
        #expect(!fixture.kinect.calls.contains(.stop))
        #expect(sensed.value == 1)
        #expect(fixture.output.frameCount == 2)

        fixture.manager.kinectSensorWanted = false
        fixture.manager.selection = .camera(id: "cam-1")
        #expect(fixture.kinect.calls.last == .stop)
        #expect(!fixture.manager.isKinectSensing)
    }

    /// Датчик дал кадры, а потом Kinect снова запускается — потерян (вебка забрала полосу USB): признак для
    /// подсказки в окне. Выключили датчик — признак снят.
    @Test func sensorLosingKinectIsReported() async throws {
        let fixture = SourceManagerFixture()
        fixture.settings.selection = .camera(id: "cam-1")
        fixture.manager.start()
        fixture.manager.kinectSensorWanted = true
        fixture.kinect.emit(.starting(attempt: 1))
        fixture.kinect.emit(.running)
        #expect(!(await eventually(timeout: 0.3) { fixture.manager.sensorLosesKinect }))
        fixture.kinect.emit(.starting(attempt: 1))
        #expect(await eventually { fixture.manager.sensorLosesKinect })

        fixture.manager.kinectSensorWanted = false
        #expect(!fixture.manager.sensorLosesKinect)
    }

    /// Источник один (вебок нет) — жест смены ничего не делает.
    @Test func gestureSwitchWithSingleSource() {
        let fixture = SourceManagerFixture()
        fixture.cameraList = []
        fixture.manager.start()
        fixture.manager.switchSource(by: 1)
        #expect(fixture.output.dimmed.isEmpty)
        #expect(fixture.scheduled.isEmpty)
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
        #expect(SourceManager.statusText(.running, fps: 29.6) == "Даёт кадры, 30 к/с")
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
