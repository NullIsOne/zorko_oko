import Foundation
import Testing
import ZorkoTestSupport
import ZorkoVision
@testable import ZorkoApp

@MainActor
@Suite struct PostureSettingsTests {
    let straight = PostureReference(position: .depth(height: 10, distance: 80), created: Date(timeIntervalSince1970: 100))
    let webcam = PostureReference(position: .face(center: 0.6, size: 0.3), created: Date(timeIntervalSince1970: 200))

    /// До 0.7 настройки нет — осанка выключена, эталонов нет.
    @Test func defaults() {
        let settings = SettingsStore(defaults: makeTestDefaults()).posture
        #expect(!settings.enabled)
        #expect(settings.sensitivity == .medium)
        #expect(settings.reminderMinutes == 10)
        #expect(settings.references.isEmpty)
    }

    /// Эталон свой у Kinect и у каждой вебки; сброс одного другие не трогает. Всё переживает перезапуск.
    @Test func referencePerSource() {
        let defaults = makeTestDefaults()
        let store = SettingsStore(defaults: defaults)
        store.posture[.kinect] = straight
        store.posture[.camera(id: "a")] = webcam
        store.posture.sensitivity = .high
        store.posture.reminderMinutes = 30

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.posture[.kinect] == straight)
        #expect(reloaded.posture[.camera(id: "a")] == webcam)
        #expect(reloaded.posture[.camera(id: "b")] == nil)
        #expect(reloaded.posture.sensitivity == .high)
        #expect(reloaded.posture.reminderMinutes == 30)
        reloaded.posture[.kinect] = nil
        #expect(reloaded.posture[.camera(id: "a")] == webcam)
        #expect(reloaded.posture[.kinect] == nil)
    }

    /// Старые, неполные и незнакомые значения читаются с умолчаниями, остальное не теряется.
    @Test func migration() throws {
        func decode(_ json: String) throws -> PostureSettings {
            try JSONDecoder().decode(PostureSettings.self, from: Data(json.utf8))
        }
        #expect(try decode("{}") == PostureSettings())
        let odd = try decode(#"{"enabled":true,"sensitivity":"extreme","reminderMinutes":7,"references":{"kinect":{"x":1}}}"#)
        #expect(odd.enabled)
        #expect(odd.sensitivity == .medium)
        #expect(odd.reminderMinutes == 10)
        #expect(odd.references.isEmpty)
    }

    /// Осанке глубина нужна только на Kinect: при вебке поток не включается.
    @Test func depthOnlyForKinect() {
        let kinect = FakeKinect()
        let app = AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                               permissions: PermissionsService(readCameraStatus: { .authorized }),
                               sink: FakeFrameSink(), kinectDevice: kinect,
                               makeCamera: { _ in FakeVideoSource() }, listCameras: { [] },
                               audio: makeTestAudio(), analyzer: nil)
        #expect(!kinect.depthEnabled)
        app.effects.postureNeedsDepth = true
        #expect(kinect.depthEnabled)
        app.effects.sourceChanged(hasDepth: false, isInfrared: false)
        #expect(!kinect.depthEnabled)
    }

    /// О наклоне сообщается, когда мотор правда двигали, а не при каждом касании ползунка.
    @Test func tiltChange() {
        let controls = KinectControls(device: FakeKinect(), settings: SettingsStore(defaults: makeTestDefaults()))
        var changes = 0
        controls.onTiltChange = { changes += 1 }
        controls.tilt = 5
        controls.applyTilt()
        controls.applyTilt()
        #expect(changes == 1)
        controls.tilt = 6
        controls.applyTilt()
        #expect(changes == 2)
    }
}
