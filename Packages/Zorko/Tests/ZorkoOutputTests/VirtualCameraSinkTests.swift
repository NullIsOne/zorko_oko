import Testing
import ZorkoCore
import ZorkoOutput

@Suite struct VirtualCameraSinkTests {
    @Test func obsTakes1080p() {
        let sink = ObsVirtualCameraSink()
        #expect(sink.formats == [.hd1080])
        #expect(sink.cameraName == "OBS Virtual Camera")
        #expect(ObsVirtualCameraSink.deviceName == ZorkoIdentity.obsCameraName)
    }

    @Test func ownExtensionTakes720pAndVGA() {
        let sink = ZorkoCameraSink()
        #expect(sink.formats == [.hd720, .vga])
        #expect(sink.cameraName == ZorkoIdentity.cameraName)
    }
}
