import CoreGraphics
import Testing
import ZorkoCore

@Suite struct FrameGeometryTests {
    @Test func crop4x3To16x9TakesCenterBand() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 640, sourceHeight: 480, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 0, y: 60, width: 640, height: 360))
    }

    /// Точка источника 4:3 в кадре 16:9: по x та же, по y — внутри вырезанной полосы.
    @Test func outputPointFollowsCrop() {
        let point = FrameGeometry.outputPoint(CGPoint(x: 0.25, y: 0.25), sourceSize: CGSize(width: 640, height: 480),
                                              targetWidth: 1280, targetHeight: 720)
        #expect(abs(point.x - 0.25) < 1e-9)
        #expect(abs(point.y - 60.0 / 360) < 1e-9)
    }

    /// Центр рта — среднее точек губ; губ нет — nil.
    @Test func mouthCenter() {
        let lips = [CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.6, y: 0.3), CGPoint(x: 0.5, y: 0.36)]
        let center = FaceFeatures(leftEye: [], rightEye: [], lips: lips).mouthCenter
        #expect(abs((center?.x ?? 0) - 0.5) < 1e-9)
        #expect(abs((center?.y ?? 0) - 0.32) < 1e-9)
        #expect(FaceFeatures(leftEye: [], rightEye: [], lips: []).mouthCenter == nil)
    }

    @Test func sameAspectKeepsWholeFrame() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 640, sourceHeight: 480, targetWidth: 640, targetHeight: 480)
        #expect(rect == CGRect(x: 0, y: 0, width: 640, height: 480))
    }

    @Test func crop16x9To4x3TakesCenterColumns() {
        let rect = FrameGeometry.aspectFillCrop(sourceWidth: 1280, sourceHeight: 720, targetWidth: 640, targetHeight: 480)
        #expect(rect == CGRect(x: 160, y: 0, width: 960, height: 720))
    }

    @Test func fitWideImageAddsTopAndBottomFields() {
        let rect = FrameGeometry.aspectFitRect(sourceWidth: 1600, sourceHeight: 400, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 0, y: 200, width: 1280, height: 320))
    }

    @Test func fitTallImageAddsSideFields() {
        let rect = FrameGeometry.aspectFitRect(sourceWidth: 400, sourceHeight: 1600, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 550, y: 0, width: 180, height: 720))
    }

    @Test func fitSquareImage() {
        let rect = FrameGeometry.aspectFitRect(sourceWidth: 1000, sourceHeight: 1000, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 280, y: 0, width: 720, height: 720))
    }

    @Test func fitSameAspectFillsOutput() {
        let rect = FrameGeometry.aspectFitRect(sourceWidth: 640, sourceHeight: 360, targetWidth: 1280, targetHeight: 720)
        #expect(rect == CGRect(x: 0, y: 0, width: 1280, height: 720))
    }
}
