import Testing
import ZorkoInput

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

@Suite struct VideoModeTests {
    /// Значения хранятся в UserDefaults с 0.1 (ключ `kinect.mode`), менять их нельзя.
    @Test func rawValuesStable() {
        #expect(VideoMode.color.rawValue == "color")
        #expect(VideoMode.infrared.rawValue == "infrared")
    }
}
