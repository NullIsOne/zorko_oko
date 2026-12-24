import AVFoundation
import Foundation
import Testing
import ZorkoCore
import ZvonkoInput
import ZvonkoOutput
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
    /// Вывод в «Zvonko Microphone» (последний созданный).
    private(set) var sink: FakeAudioSink?
    /// Какие устройства «есть» в системе (UID).
    var presentDevices: Set<String> = []
    let withKinect: Bool

    init(withKinect: Bool = false) {
        self.withKinect = withKinect
    }

    lazy var permission = MicrophonePermission { [unowned self] in permissionStatus }

    lazy var audio = AudioContainer(
        settings: settings, permission: permission, devices: devices,
        makeSystemSource: { [unowned self] id in make(id) },
        makeKinectSource: withKinect ? { [unowned self] in make("kinect") } : nil,
        makeSink: { [unowned self] in
            let sink = FakeAudioSink(deviceName: ZvonkoIdentity.microphoneName)
            self.sink = sink
            return sink
        },
        deviceExists: { [unowned self] uid in presentDevices.contains(uid) },
        installer: installer,
        inputVolume: inputVolume,
        makeEchoReference: { [unowned self] in echoSource },
        soundCheckPlayer: soundCheckPlayer
    )

    let soundCheckPlayer = FakeSoundCheckPlayer()

    let echoSource = FakeEchoReference()

    let inputVolume = FakeInputVolume(["usb-headset": 0.33])

    lazy var installer = MicPlugInInstaller(
        bundledURL: nil, installDirectory: URL(fileURLWithPath: "/nonexistent-zvonko-tests"),
        deviceExists: { false }, runPrivileged: { _ in }, restartDelay: .zero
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
    /// По умолчанию — системный микрофон macOS.
    @Test func startsSystemDefaultByDefault() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        #expect(fixture.sources.selection == .systemDefault)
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

    /// Сохранённое прежней версией «как камера» молча становится «По умолчанию в macOS».
    @Test func oldFollowCameraMigratesToSystemDefault() {
        let fixture = AudioFixture()
        fixture.defaults.set(Data(#"{"followCamera":{}}"#.utf8), forKey: "audio.source")
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        #expect(fixture.sources.selection == .systemDefault)
        #expect(fixture.labels == [nil])
    }

    /// Явный выбор: Kinect и конкретный микрофон, выбор сохраняется в настройках.
    @Test func explicitChoicesAreStored() {
        let fixture = AudioFixture(withKinect: true)
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.sources.selection = .kinect
        #expect(fixture.labels == [nil, "kinect"])
        #expect(fixture.created[0].calls == [.start, .stop])
        fixture.sources.selection = .device(id: "webcam")
        #expect(fixture.labels == [nil, "kinect", "webcam"])
        #expect(fixture.settings.source == .device(id: "webcam"))
        #expect(AudioSettingsStore(defaults: fixture.defaults).source == .device(id: "webcam"))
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
    @Test func deviceListChanges() async {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.sources.selection = .device(id: "webcam")
        #expect(fixture.labels == [nil, "webcam"])

        // Вебку выдернули: пишем системный микрофон и честно говорим об этом, пункт — с именем вебки.
        fixture.devices.set([AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone")])
        #expect(fixture.sources.devices.map(\.id) == ["builtin"])
        #expect(fixture.sources.selectedDeviceMissing)
        #expect(fixture.labels == [nil, "webcam", nil])
        fixture.last?.emit(AudioInputFormat(deviceName: "MacBook Pro Microphone", deviceUID: "builtin", channelCount: 1,
                                            sampleRate: 48000))
        let model = AudioViewModel(audio: fixture.audio)
        #expect(await eventuallyAudio { model.sourceName == "MacBook Pro Microphone" })
        #expect(model.options.last == AudioSourceOption(selection: .device(id: "webcam"), title: "GENERAL WEBCAM — не подключён"))
        #expect(model.substitutionNote == "GENERAL WEBCAM — не подключён, сейчас: MacBook Pro Microphone")

        // Подключили обратно: снова вебка, подсказки нет.
        fixture.devices.set([AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone"),
                             AudioDeviceInfo(id: "webcam", name: "GENERAL WEBCAM")])
        #expect(!fixture.sources.selectedDeviceMissing)
        #expect(fixture.labels == [nil, "webcam", nil, "webcam"])
        #expect(model.substitutionNote == nil)
    }

    /// С прошлого запуска запомнился микрофон, которого больше нет (или служебный агрегат), — молча «По умолчанию»,
    /// без пункта «Отключённый микрофон».
    @Test func staleStoredDeviceFallsBackToSystemDefault() {
        for stored in ["CADefaultDeviceAggregate-19744-1", "gone-headset"] {
            let fixture = AudioFixture()
            fixture.settings.source = .device(id: stored)
            fixture.audio.start()
            defer { fixture.audio.shutdown() }
            #expect(fixture.sources.selection == .systemDefault)
            #expect(fixture.settings.source == .systemDefault)
            #expect(fixture.labels == [nil])
            let model = AudioViewModel(audio: fixture.audio)
            #expect(!model.options.contains { $0.title.contains("не подключён") || $0.title.hasPrefix("CADefault") })
            #expect(model.substitutionNote == nil)
        }
    }

    /// Kinect до шага 5 выбрать нельзя, сохранённый выбор Kinect не держится.
    @Test func kinectNotSelectableBeforeStep5() {
        let fixture = AudioFixture()
        fixture.settings.source = .kinect
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        #expect(fixture.sources.selection == .systemDefault)
        fixture.sources.selection = .kinect
        #expect(fixture.sources.selection == .systemDefault)
        #expect(fixture.settings.source == .systemDefault)
        #expect(fixture.labels == [nil])
        #expect(AudioViewModel(audio: fixture.audio).substitutionNote == nil)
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
        let expected = ["По умолчанию в macOS", AudioViewModel.kinectPendingTitle, "MacBook Pro Microphone"]
        #expect(model.options.map(\.title) == expected)
    }

    /// Kinect в списке всегда, под понятным именем; до шага 5 (без звука Kinect) — серый с подсказкой.
    @Test func kinectOptionAlwaysVisible() {
        let pending = AudioViewModel(audio: AudioFixture().audio).options.first { $0.selection == .kinect }
        #expect(pending?.title == "Kinect (4 микрофона) — появится в шаге 5")
        #expect(pending?.isEnabled == false)
        let ready = AudioViewModel(audio: AudioFixture(withKinect: true).audio).options.first { $0.selection == .kinect }
        #expect(ready?.title == "Kinect (4 микрофона)")
        #expect(ready?.isEnabled == true)
    }

    /// Виртуальные устройства других приложений — только по переключателю; выбранное остаётся видно и после
    /// выключения переключателя.
    @Test func virtualDevicesToggle() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.devices.set([
            AudioDeviceInfo(id: "builtin", name: "MacBook Pro Microphone"),
            AudioDeviceInfo(id: "zoom", name: "ZoomAudioDevice", kind: .virtual),
            AudioDeviceInfo(id: "CADefaultDeviceAggregate-1-1", name: "CADefaultDeviceAggregate-1-1", kind: .systemPrivate),
        ])
        let model = AudioViewModel(audio: fixture.audio)
        #expect(!model.options.contains { $0.title == "ZoomAudioDevice" })
        #expect(!model.options.contains { $0.title.hasPrefix("CADefaultDeviceAggregate") })

        model.showVirtualDevices = true
        #expect(fixture.settings.showVirtualDevices)
        #expect(model.options.contains { $0.title == "ZoomAudioDevice" })
        #expect(!model.options.contains { $0.title.hasPrefix("CADefaultDeviceAggregate") })

        model.selection = .device(id: "zoom")
        #expect(fixture.labels.last == "zoom")
        // Переключатель выключили — выбранное виртуальное больше не показывается, возвращаемся к «По умолчанию».
        model.showVirtualDevices = false
        #expect(model.selection == .systemDefault)
        #expect(!model.options.contains { $0.title.contains("ZoomAudioDevice") })
    }

    @Test func resolveRules() {
        #expect(AudioSourceManager.resolve(.systemDefault, kinectAvailable: true) == .system(deviceID: nil))
        #expect(AudioSourceManager.resolve(.kinect, kinectAvailable: true) == .kinect)
        #expect(AudioSourceManager.resolve(.kinect, kinectAvailable: false) == .system(deviceID: nil))
        #expect(AudioSourceManager.resolve(.device(id: "x"), kinectAvailable: true) == .system(deviceID: "x"))
        #expect(AudioSourceManager.resolve(.device(id: "x"), kinectAvailable: true, devicePresent: false)
            == .system(deviceID: nil))
    }

    @Test func statusTexts() {
        #expect(AudioSourceManager.statusText(.running) == "Звук идёт")
        #expect(AudioSourceManager.statusText(.starting(attempt: 2)) == "Запуск, попытка 2…")
        #expect(AudioSourceManager.statusText(.waitingForDevice) == "Ждём микрофон")
        #expect(AudioSourceManager.statusText(.failed("Нет разрешения")) == "Нет разрешения")
    }
}

/// Мьют «Zvonko Microphone»: кнопка в панели (модель), тишина в звонок, не сохраняется.
@MainActor
@Suite struct MuteControlTests {
    /// Кнопка переключает мьют: строка «Zvonko Microphone» говорит, что идёт тишина; конвейер в мьюте.
    @Test func buttonTogglesMute() {
        let fixture = AudioFixture()
        let model = AudioViewModel(audio: fixture.audio)
        var changes: [Bool] = []
        fixture.audio.controller.onMuteChange = { changes.append($0) }
        #expect(!model.isMuted)
        #expect(model.muteSymbol == "mic.fill")
        #expect(model.muteActionTitle == "Выключить микрофон")
        model.toggleMute()
        #expect(model.isMuted)
        #expect(fixture.audio.controller.processor.pipeline.isMuted)
        #expect(model.outputStatusText == AudioViewModel.mutedStatus)
        #expect(model.muteSymbol == "mic.slash.fill")
        #expect(model.muteActionTitle == "Включить микрофон")
        model.toggleMute()
        #expect(!fixture.audio.controller.processor.pipeline.isMuted)
        #expect(model.outputStatusText != AudioViewModel.mutedStatus)
        #expect(changes == [true, false])
    }

    /// Мьют не переживает перезапуск: настройки его не хранят, новый запуск — без мьюта.
    @Test func muteNotPersisted() {
        let fixture = AudioFixture()
        let before = Set(fixture.defaults.dictionaryRepresentation().keys)
        fixture.audio.controller.isMuted = true
        let after = Set(fixture.defaults.dictionaryRepresentation().keys)
        #expect(after == before)
        #expect(!after.contains { $0.localizedCaseInsensitiveContains("mute") })
        let restarted = AudioContainer(settings: AudioSettingsStore(defaults: fixture.defaults), permission: fixture.permission,
                                       devices: fixture.devices, makeSystemSource: { FakeAudioSource(label: $0) },
                                       makeSink: { FakeAudioSink() }, deviceExists: { _ in false },
                                       inputVolume: FakeInputVolume(), makeEchoReference: nil)
        #expect(!restarted.controller.isMuted)
        #expect(!restarted.controller.processor.pipeline.isMuted)
    }
}
