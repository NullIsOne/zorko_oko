import Foundation
import Testing
import ZorkoTestSupport
import ZorkoVision
import ZvonkoKit
@testable import ZorkoApp

@MainActor
final class FakePostureNotifier: PostureNotifying {
    private(set) var reminders = 0
    private(set) var withdrawals = 0

    func remind() {
        reminders += 1
    }

    func withdraw() {
        withdrawals += 1
    }
}

/// Осанка с подставными часами, разрешением и уведомлениями; положения подаются 2 раза в секунду.
@MainActor
final class PostureFixture {
    static let straight = PosturePosition.depth(height: 10, distance: 80)
    static let slouch = PosturePosition.depth(height: 2, distance: 70)

    let time = Box<TimeInterval>(1000)
    let access: Box<NotificationPermission.Status>
    let requests = Box(0)
    let notifier = FakePostureNotifier()
    let store: SettingsStore
    let permission: NotificationPermission
    let controller: PostureController

    init(access: NotificationPermission.Status = .authorized, enabled: Bool = true, reference: PosturePosition? = straight,
         defaults: UserDefaults = makeTestDefaults()) async {
        let box = Box(access)
        self.access = box
        store = SettingsStore(defaults: defaults)
        store.posture.enabled = enabled
        store.posture[.kinect] = reference.map { PostureReference(position: $0) }
        permission = NotificationPermission(readStatus: { box.value }, requestAccess: { [requests] in
            requests.update { $0 += 1 }
            return box.value == .authorized
        }, openSettings: {})
        controller = PostureController(store: store, analyzer: nil, permission: permission, notifier: notifier) { [time] in
            time.value
        }
        await permission.refresh()
        controller.sourceChanged(to: .kinect)
        time.value += 10
    }

    func sit(_ position: PosturePosition?, seconds: TimeInterval, source: PostureSource = .kinect) {
        for step in 0 ..< Int(seconds * 2) {
            time.value += 0.5
            let now = time.value
            controller.observe(position.map { PostureSample(time: now, source: source, position: $0) }, time: now)
            if step.isMultiple(of: 2) {
                controller.tick()
            }
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct PostureControllerTests {
    /// Сутулость 30 с — значок и уведомление; выпрямился — значок прежний, уведомление убрано.
    @Test func alertsAndRecovers() async {
        let fixture = await PostureFixture()
        fixture.sit(PostureFixture.straight, seconds: 20)
        fixture.sit(PostureFixture.slouch, seconds: 25)
        #expect(!fixture.controller.isAlerting)
        fixture.sit(PostureFixture.slouch, seconds: 10)
        #expect(fixture.controller.isAlerting)
        #expect(fixture.notifier.reminders == 1)
        let withdrawals = fixture.notifier.withdrawals
        fixture.sit(PostureFixture.straight, seconds: 6)
        #expect(!fixture.controller.isAlerting)
        #expect(fixture.notifier.withdrawals == withdrawals + 1)
    }

    /// Не чаще раза в интервал: и пока сутулишься дальше, и если выпрямился и ссутулился снова.
    @Test func interval() async {
        let fixture = await PostureFixture()
        fixture.controller.settings.reminderMinutes = 5
        fixture.sit(PostureFixture.slouch, seconds: 35)
        #expect(fixture.notifier.reminders == 1)
        #expect(fixture.controller.lastSkip == nil)
        fixture.sit(PostureFixture.straight, seconds: 10)
        fixture.sit(PostureFixture.slouch, seconds: 60)
        #expect(fixture.controller.isAlerting)
        #expect(fixture.notifier.reminders == 1)
        #expect(fixture.controller.lastSkip == .interval)
        // Интервал прошёл, поза всё ещё плохая — напоминание приходит само.
        fixture.sit(PostureFixture.slouch, seconds: 240)
        #expect(fixture.notifier.reminders == 2)
        fixture.sit(PostureFixture.slouch, seconds: 270)
        #expect(fixture.notifier.reminders == 2)
        fixture.sit(PostureFixture.slouch, seconds: 30)
        #expect(fixture.notifier.reminders == 3)
    }

    /// Выпрямился, прошёл интервал, ссутулился снова — новое напоминание сразу после 30 с.
    @Test func remindsAgainAfterRecovery() async {
        let fixture = await PostureFixture()
        fixture.sit(PostureFixture.slouch, seconds: 35)
        fixture.sit(PostureFixture.straight, seconds: 600)
        #expect(fixture.notifier.reminders == 1)
        fixture.sit(PostureFixture.slouch, seconds: 35)
        #expect(fixture.notifier.reminders == 2)
    }

    /// Во время звонка меняется только значок; звонок кончился, а поза плохая — уведомление приходит.
    @Test func callKeepsOnlyIcon() async {
        let fixture = await PostureFixture()
        // Мост OBS не говорит, читают ли камеру, — звонок виден по микрофону.
        fixture.controller.cameraInUse = nil
        fixture.controller.microphoneListened = true
        fixture.sit(PostureFixture.slouch, seconds: 60)
        #expect(fixture.controller.isAlerting)
        #expect(fixture.notifier.reminders == 0)
        #expect(fixture.controller.lastSkip == .call)
        fixture.controller.microphoneListened = false
        fixture.controller.cameraInUse = true
        fixture.sit(PostureFixture.slouch, seconds: 5)
        #expect(fixture.notifier.reminders == 0)
        fixture.controller.cameraInUse = false
        fixture.sit(PostureFixture.slouch, seconds: 2)
        #expect(fixture.notifier.reminders == 1)
    }

    /// Уведомления запрещены: значок работает, уведомлений нет.
    @Test func deniedPermissionKeepsIcon() async {
        let fixture = await PostureFixture(access: .denied)
        fixture.sit(PostureFixture.slouch, seconds: 60)
        #expect(fixture.controller.isAlerting)
        #expect(fixture.notifier.reminders == 0)
        #expect(fixture.controller.lastSkip == .permission)
    }

    /// Без эталона молчим.
    @Test func silentWithoutReference() async {
        let fixture = await PostureFixture(reference: nil)
        fixture.sit(PostureFixture.slouch, seconds: 120)
        #expect(fixture.controller.reading?.state == .noReference)
        #expect(!fixture.controller.isAlerting)
        #expect(fixture.notifier.reminders == 0)
    }

    /// «Запомнить»: медиана за 3 с становится эталоном этой камеры и сохраняется.
    @Test func remember() async throws {
        let fixture = await PostureFixture(reference: nil)
        fixture.controller.remember()
        fixture.sit(PostureFixture.straight, seconds: 2)
        #expect(fixture.controller.reference == nil)
        fixture.sit(PostureFixture.straight, seconds: 2)
        #expect(fixture.controller.capture == .idle)
        #expect(fixture.controller.reference?.position == PostureFixture.straight)
        #expect(fixture.store.posture[.kinect]?.position == PostureFixture.straight)
        fixture.sit(PostureFixture.slouch, seconds: 35)
        #expect(fixture.controller.isAlerting)
    }

    /// Лица не было — эталон не меняется, видно, что не вышло. Кадров нет вовсе — то же, по таймеру.
    @Test func rememberWithoutFace() async {
        let fixture = await PostureFixture()
        fixture.controller.remember()
        fixture.sit(nil, seconds: 4)
        #expect(fixture.controller.capture == .failed)
        #expect(fixture.controller.reference?.position == PostureFixture.straight)
        fixture.controller.remember()
        fixture.time.value += 4
        fixture.controller.tick()
        #expect(fixture.controller.capture == .failed)
    }

    /// Другая камера — свой эталон; кадры прежней после смены не считаются.
    @Test func sourceChange() async {
        let fixture = await PostureFixture()
        fixture.sit(PostureFixture.slouch, seconds: 35)
        #expect(fixture.controller.isAlerting)
        fixture.controller.sourceChanged(to: .camera(id: "cam"))
        #expect(!fixture.controller.isAlerting)
        #expect(fixture.controller.reference == nil)
        fixture.sit(PostureFixture.slouch, seconds: 40)
        #expect(fixture.controller.reading?.position == nil)
        #expect(!fixture.controller.isAlerting)
        fixture.sit(.face(center: 0.5, size: 0.3), seconds: 5, source: .camera(id: "cam"))
        #expect(fixture.controller.reading?.state == .noReference)
        fixture.controller.sourceChanged(to: .kinect)
        #expect(fixture.controller.reference?.position == PostureFixture.straight)
    }

    /// Мотор сменил наклон — эталон Kinect сброшен, эталоны вебок на месте, напоминаний нет до нового.
    @Test func tiltDropsKinectReference() async {
        let fixture = await PostureFixture()
        fixture.controller.settings[.camera(id: "cam")] = PostureReference(position: .face(center: 0.5, size: 0.3))
        fixture.controller.kinectTiltChanged()
        #expect(fixture.controller.reference == nil)
        #expect(fixture.controller.tiltDroppedReference)
        #expect(fixture.controller.settings[.camera(id: "cam")] != nil)
        fixture.sit(PostureFixture.slouch, seconds: 60)
        #expect(!fixture.controller.isAlerting)
        fixture.controller.remember()
        fixture.sit(PostureFixture.straight, seconds: 4)
        #expect(!fixture.controller.tiltDroppedReference)
        #expect(fixture.controller.reference != nil)
    }

    /// Кадры кончились (камеру отключили) — «не видно», значок прежний.
    @Test func silenceIsNotVisible() async {
        let fixture = await PostureFixture()
        fixture.sit(PostureFixture.slouch, seconds: 35)
        for _ in 0 ..< 5 {
            fixture.time.value += 1
            fixture.controller.tick()
        }
        #expect(fixture.controller.reading?.state == .notVisible)
        #expect(!fixture.controller.isAlerting)
    }

    /// Разрешение спрашивается только при включении: ни при запуске, ни при выключении.
    @Test func permissionOnlyWhenTurnedOn() async {
        let fixture = await PostureFixture(access: .notDetermined, enabled: false)
        fixture.controller.start()
        #expect(fixture.requests.value == 0)
        fixture.controller.settings.enabled = true
        #expect(await eventually { fixture.requests.value == 1 })
        #expect(await eventually { fixture.permission.isDenied })
        fixture.controller.settings.enabled = false
        fixture.controller.shutdown()

        let relaunched = await PostureFixture(access: .notDetermined)
        relaunched.controller.start()
        relaunched.sit(PostureFixture.slouch, seconds: 40)
        #expect(relaunched.requests.value == 0)
        relaunched.controller.shutdown()
    }

    /// Выключили — значок прежний, образцы не считаются.
    @Test func turnedOff() async {
        let fixture = await PostureFixture()
        fixture.sit(PostureFixture.slouch, seconds: 35)
        fixture.controller.settings.enabled = false
        #expect(!fixture.controller.isAlerting)
        fixture.sit(PostureFixture.slouch, seconds: 60)
        #expect(fixture.controller.reading == nil)
        #expect(fixture.notifier.reminders == 1)
    }

    /// Приложение целиком: осанка включает глубину Kinect, наклон мотора сбрасывает эталон, анализатор слушают,
    /// только пока осанка включена.
    @Test func wiring() async {
        let kinect = FakeKinect()
        let defaults = makeTestDefaults()
        let store = SettingsStore(defaults: defaults)
        store.posture[.kinect] = PostureReference(position: PostureFixture.straight)
        let analyzer = FaceLandmarksAnalyzer(next: nil)
        let permissions = PermissionsService(readCameraStatus: { .authorized }, notifications:
            NotificationPermission(readStatus: { .authorized }, requestAccess: { true }, openSettings: {}))
        let app = AppContainer(settings: store, permissions: permissions, sink: FakeFrameSink(), kinectDevice: kinect,
                               makeCamera: { _ in FakeVideoSource() }, listCameras: { [] }, audio: makeTestAudio(),
                               analyzer: analyzer, postureNotifier: FakePostureNotifier())
        app.start()
        defer { app.shutdown() }
        #expect(analyzer.onObservation == nil)
        app.posture.settings.enabled = true
        #expect(analyzer.onObservation != nil)
        #expect(kinect.depthEnabled)
        app.kinect.tilt = 5
        app.kinect.applyTilt()
        #expect(app.posture.reference == nil)
        app.posture.settings.enabled = false
        #expect(analyzer.onObservation == nil)
        #expect(!kinect.depthEnabled)
        app.audio.output.onListenedChange?(true)
        #expect(app.posture.isInCall)
    }
}
