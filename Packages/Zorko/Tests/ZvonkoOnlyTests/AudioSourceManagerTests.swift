import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoInput
import ZvonkoTestSupport
@testable import ZvonkoKit

@MainActor
final class AudioFixture {
    let defaults = makeAudioTestDefaults()
    lazy var settings = AudioSettingsStore(defaults: defaults)
    let devices = FakeAudioDevices([
        AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone"),
        AudioDeviceInfo(id: "webcam", name: "GENERAL WEBCAM"),
    ], defaultUID: "builtin")
    var permissionStatus = AVAuthorizationStatus.authorized
    private(set) var created: [FakeAudioSource] = []
    let withKinect: Bool

    init(withKinect: Bool = false) {
        self.withKinect = withKinect
    }

    lazy var permission = MicrophonePermission { [unowned self] in permissionStatus }

    lazy var audio = AudioContainer(
        settings: settings, permission: permission, devices: devices,
        makeSystemSource: { [unowned self] id in make(id) },
        makeKinectSource: withKinect ? { [unowned self] in make("kinect") } : nil
    )

    var sources: AudioSourceManager { audio.sources }
    var last: FakeAudioSource? { created.last }
    var labels: [String?] { created.map(\.label) }

    private func make(_ label: String?) -> FakeAudioSource {
        let source = FakeAudioSource(label: label)
        created.append(source)
        return source
    }
}

@MainActor
@Suite struct AudioSourceManagerTests {
    /// По умолчанию «как камера»; без Kinect это системный микрофон по умолчанию.
    @Test func startsSystemDefaultByDefault() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        #expect(fixture.sources.selection == .followCamera)
        #expect(fixture.labels == [nil])
        #expect(fixture.last?.isStarted == true)
        #expect(fixture.sources.devices.map(\.id) == ["builtin", "webcam"])

        fixture.last?.emit(.starting(attempt: 1))
        #expect(await eventuallyAudio { fixture.sources.state == .starting(attempt: 1) })
        fixture.last?.emit(AudioInputFormat(deviceName: "MacBook Pro Microphone", channelCount: 1, sampleRate: 48000))
        fixture.last?.emit(.running)
        #expect(await eventuallyAudio { fixture.sources.state == .running })
        #expect(fixture.sources.sourceName == "MacBook Pro Microphone")
    }

    /// «Как камера»: камера Kinect → микрофоны Kinect, вебка → снова системный микрофон.
    @Test func followsCameraToKinect() {
        let fixture = AudioFixture(withKinect: true)
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        #expect(fixture.labels == [nil])

        fixture.sources.cameraIsKinect = true
        #expect(fixture.labels == [nil, "kinect"])
        #expect(fixture.created[0].calls == [.start, .stop])
        #expect(fixture.sources.resolved == .kinect)

        fixture.sources.cameraIsKinect = false
        #expect(fixture.labels == [nil, "kinect", nil])
    }

    /// Звука Kinect в сборке нет (до шага 5): смена камеры не дёргает микрофон.
    @Test func kinectCameraWithoutKinectAudioKeepsMicrophone() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.sources.cameraIsKinect = true
        #expect(fixture.labels == [nil])
        #expect(fixture.sources.resolved == .system(deviceID: nil))
    }

    /// Выбранный вручную микрофон не зависит от камеры и сохраняется в настройках.
    @Test func explicitDeviceIsStoredAndIndependentOfCamera() {
        let fixture = AudioFixture(withKinect: true)
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.sources.selection = .device(id: "webcam")
        #expect(fixture.labels == [nil, "webcam"])
        #expect(fixture.settings.source == .device(id: "webcam"))

        fixture.sources.cameraIsKinect = true
        #expect(fixture.labels == [nil, "webcam"])

        let restored = AudioSettingsStore(defaults: fixture.defaults)
        #expect(restored.source == .device(id: "webcam"))
    }

    /// Состояние от прежнего источника после переключения не перебивает текущее.
    @Test func ignoresStaleSourceState() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let old = fixture.last
        fixture.sources.selection = .device(id: "webcam")
        old?.emit(.failed("старый"))
        fixture.last?.emit(.running)
        #expect(await eventuallyAudio { fixture.sources.state == .running })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(fixture.sources.state == .running)
    }

    /// Устройство пропало и вернулось: список обновляется, выбранный отключённый микрофон остаётся в выборе.
    @Test func deviceListChanges() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.sources.selection = .device(id: "webcam")
        fixture.devices.set([AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone")])
        #expect(fixture.sources.devices.map(\.id) == ["builtin"])
        #expect(fixture.sources.selectedDeviceMissing)

        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.options.last == AudioSourceOption(selection: .device(id: "webcam"), title: "Отключённый микрофон"))
        #expect(model.sourceName == "Отключённый микрофон")

        // Подключили обратно: источник тот же (повторы — его забота), имя вернулось.
        fixture.devices.set([AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone"),
                             AudioDeviceInfo(id: "webcam", name: "GENERAL WEBCAM")])
        #expect(!fixture.sources.selectedDeviceMissing)
        #expect(fixture.labels == [nil, "webcam"])
    }

    /// Наш виртуальный микрофон в выбор не попадает.
    @Test func ownDevicesAreNotOffered() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.devices.set([
            AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone"),
            AudioDeviceInfo(id: ZvonkoIdentity.microphoneUID, name: ZvonkoIdentity.microphoneName),
        ])
        let model = AudioViewModel(audio: fixture.audio)
        #expect(model.options.map(\.title) == ["Как камера", "По умолчанию в macOS", "MacBook Pro Microphone"])
    }

    @Test func kinectOptionOnlyWithKinectAudio() {
        #expect(!AudioViewModel(audio: AudioFixture().audio).options.contains { $0.selection == .kinect })
        #expect(AudioViewModel(audio: AudioFixture(withKinect: true).audio).options.contains { $0.selection == .kinect })
    }

    @Test func resolveRules() {
        #expect(AudioSourceManager.resolve(.followCamera, cameraIsKinect: true, kinectAvailable: true) == .kinect)
        #expect(AudioSourceManager.resolve(.followCamera, cameraIsKinect: false, kinectAvailable: true) == .system(deviceID: nil))
        #expect(AudioSourceManager.resolve(.followCamera, cameraIsKinect: true, kinectAvailable: false)
            == .system(deviceID: nil))
        #expect(AudioSourceManager.resolve(.kinect, cameraIsKinect: false, kinectAvailable: true) == .kinect)
        #expect(AudioSourceManager.resolve(.systemDefault, cameraIsKinect: true, kinectAvailable: true) == .system(deviceID: nil))
        #expect(AudioSourceManager.resolve(.device(id: "x"), cameraIsKinect: true, kinectAvailable: true)
            == .system(deviceID: "x"))
    }

    @Test func statusTexts() {
        #expect(AudioSourceManager.statusText(.running) == "Звук идёт")
        #expect(AudioSourceManager.statusText(.starting(attempt: 2)) == "Запуск, попытка 2…")
        #expect(AudioSourceManager.statusText(.waitingForDevice) == "Ждём микрофон")
        #expect(AudioSourceManager.statusText(.failed("Нет разрешения")) == "Нет разрешения")
    }
}
