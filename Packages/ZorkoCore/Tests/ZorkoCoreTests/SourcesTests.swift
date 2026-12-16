import Testing
import ZorkoShared
@testable import ZorkoCore

@Suite struct CameraListTests {
    @Test func ownOutputCamerasExcluded() {
        let cameras = [
            CameraInfo(id: "1", name: "GENERAL WEBCAM", modelID: "UVC Camera VendorID_6975 ProductID_8194", manufacturer: "Unknown"),
            CameraInfo(id: "2", name: "Zorko Camera", modelID: "Zorko Camera", manufacturer: "Zorko Oko"),
            CameraInfo(id: "3", name: "Камера MacBook Pro", modelID: "Apple", manufacturer: "Apple Inc."),
            CameraInfo(id: "4", name: "Переименованная", modelID: "Zorko Camera", manufacturer: "Zorko Oko"),
            CameraInfo(id: "5", name: "OBS Virtual Camera", modelID: "OBS Virtual Camera", manufacturer: "OBS Project"),
        ]
        #expect(CameraList.filtered(cameras).map(\.id) == ["1", "3"])
    }

    @Test func bestFormatUpTo720p() {
        let formats = [
            CameraFormatCandidate(width: 1920, height: 1080, maxFrameRate: 30),
            CameraFormatCandidate(width: 1280, height: 720, maxFrameRate: 10),
            CameraFormatCandidate(width: 640, height: 480, maxFrameRate: 30),
            CameraFormatCandidate(width: 640, height: 360, maxFrameRate: 30),
        ]
        // 1280×720 даёт только 10 к/с, поэтому берём 640×480 при 30.
        #expect(CameraFormatCandidate.bestIndex(formats) == 2)
        #expect(CameraFormatCandidate.bestIndex([CameraFormatCandidate(width: 1920, height: 1080, maxFrameRate: 30),
                                                 CameraFormatCandidate(width: 3840, height: 2160, maxFrameRate: 30)]) == 0)
        #expect(CameraFormatCandidate.bestIndex([]) == nil)
    }
}

@Suite struct RetryPolicyTests {
    let policy = RetryPolicy.kinect

    @Test func quickRetriesThenWaitForDevice() {
        #expect(policy.delay(beforeAttempt: 1) == 0)
        #expect(policy.delay(beforeAttempt: 2) == 0.5)
        #expect(policy.delay(beforeAttempt: 4) == 2)
        #expect(policy.delay(beforeAttempt: 5) == policy.devicePollInterval)
        #expect(policy.maxQuickAttempts == 4)
        #expect(!policy.isWaitingForDevice(beforeAttempt: 4))
        #expect(policy.isWaitingForDevice(beforeAttempt: 5))
    }

    @Test func watchdog() {
        #expect(!policy.isStalled(now: 2.5, startedAt: 0, lastFrameAt: nil))
        #expect(policy.isStalled(now: 3.5, startedAt: 0, lastFrameAt: nil))
        #expect(!policy.isStalled(now: 11.5, startedAt: 0, lastFrameAt: 10))
        #expect(policy.isStalled(now: 12.5, startedAt: 0, lastFrameAt: 10))
    }
}
