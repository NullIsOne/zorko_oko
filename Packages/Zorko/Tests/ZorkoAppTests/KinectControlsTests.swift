import Testing
import ZorkoInput
import ZorkoTestSupport
@testable import ZorkoApp

@MainActor
@Suite struct KinectControlsTests {
    @Test func indicatorRules() {
        // Звонок читает камеру → мигает красным; не читает → зелёный.
        #expect(KinectControls.indicator(enabled: true, outputInUse: true, kinectRunning: false) == .recording)
        #expect(KinectControls.indicator(enabled: true, outputInUse: false, kinectRunning: true) == .idle)
        // Определить нельзя (мост OBS) → «идёт запись», пока Kinect отдаёт кадры.
        #expect(KinectControls.indicator(enabled: true, outputInUse: nil, kinectRunning: true) == .recording)
        #expect(KinectControls.indicator(enabled: true, outputInUse: nil, kinectRunning: false) == .idle)
        // Индикатор выключен → всегда зелёный.
        #expect(KinectControls.indicator(enabled: false, outputInUse: true, kinectRunning: true) == .idle)
    }

    @Test func indicatorFollowsKinectAndSetting() {
        let kinect = FakeKinect()
        let controls = KinectControls(device: kinect, settings: SettingsStore(defaults: makeTestDefaults()))
        controls.outputInUseChanged(nil)
        #expect(kinect.indicator == .idle)
        controls.kinectRunningChanged(true)
        #expect(kinect.indicator == .recording)
        controls.recordingIndicator = false
        #expect(kinect.indicator == .idle)
        controls.recordingIndicator = true
        controls.kinectRunningChanged(false)
        #expect(kinect.indicator == .idle)
    }

    @Test func modeGoesToDeviceAndSettings() {
        let kinect = FakeKinect()
        let settings = SettingsStore(defaults: makeTestDefaults())
        settings.kinectMode = .infrared
        let controls = KinectControls(device: kinect, settings: settings)
        #expect(kinect.mode == .infrared)
        controls.mode = .color
        #expect(kinect.mode == .color)
        #expect(settings.kinectMode == .color)
    }

    @Test func tiltAndMotor() async {
        let kinect = FakeKinect()
        let controls = KinectControls(device: kinect, settings: SettingsStore(defaults: makeTestDefaults()))
        controls.tilt = 10
        controls.applyTilt()
        controls.retryMotor()
        #expect(kinect.tilts == [10])
        #expect(kinect.motorRetries == 1)
        #expect(controls.tiltRange == -27 ... 27)

        #expect(!controls.motorAvailable)
        kinect.onMotorAvailability?(true)
        #expect(await eventually { controls.motorAvailable })
    }
}
