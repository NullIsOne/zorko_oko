import AVFoundation
import CoreGraphics
import Testing
import ZorkoCore
import ZorkoInput
import ZorkoTestSupport
@testable import ZorkoApp

@MainActor
@Suite struct AppContainerTests {
    func makeContainer(kinect: FakeKinect, sink: FakeFrameSink) -> AppContainer {
        AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                     sink: sink,
                     kinectDevice: kinect,
                     makeCamera: { _ in FakeVideoSource() },
                     listCameras: { [] },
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
