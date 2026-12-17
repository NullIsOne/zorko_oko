import CoreGraphics
import Testing
import ZorkoCore

@Suite struct FrameGeometryTests {
    @Test func crop4x3To16x9TakesCenterBand() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 640, sourceHeight: 480, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 0, y: 60, width: 640, height: 360))
    }

    @Test func sameAspectKeepsWholeFrame() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 640, sourceHeight: 480, targetWidth: 640, targetHeight: 480)
        #expect(rect == CGRect(x: 0, y: 0, width: 640, height: 480))
    }

    @Test func crop16x9To4x3TakesCenterColumns() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 1280, sourceHeight: 720, targetWidth: 640, targetHeight: 480)
        #expect(rect == CGRect(x: 160, y: 0, width: 960, height: 720))
    }
}
