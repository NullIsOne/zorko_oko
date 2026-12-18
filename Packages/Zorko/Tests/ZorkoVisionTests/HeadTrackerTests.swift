import CoreVideo
import Foundation
import Testing
import ZorkoCore
@testable import ZorkoVision

@Suite struct HeadTrackerTests {
    /// Лицо по центру — прямо; у края кадра — половина угла обзора, знак по `imageToArraySign`.
    @Test func faceCenterToDegrees() {
        #expect(abs(HeadTracker.degrees(faceCenterX: 0.5)) < 1e-9)
        let edge = HeadTracker.degrees(faceCenterX: 1)
        #expect(abs(abs(edge) - HeadTracker.horizontalFieldOfView / 2) < 1e-6)
        #expect(edge * HeadTracker.imageToArraySign > 0)
        #expect(HeadTracker.degrees(faceCenterX: 0.25) == -HeadTracker.degrees(faceCenterX: 0.75))
    }

    /// Пока трекинг не нужен, кадр просто уходит дальше, угла нет.
    @Test func idleWithoutTracking() throws {
        let tracker = HeadTracker(next: nil)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = VideoFrame(pixelBuffer: try #require(buffer))
        let out = tracker.analyze(frame, requirements: [])
        #expect(out.pixelBuffer === frame.pixelBuffer)
        #expect(tracker.headDegrees == nil)
    }
}

@Suite struct FaceLandmarksTests {
    /// Точки Vision даны в долях рамки лица — переводим в доли кадра.
    @Test func pointsToImage() {
        let box = CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.3)
        let points = FaceLandmarksAnalyzer.imagePoints([CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 1)], faceBox: box)
        #expect(abs(points[0].x - 0.4) < 1e-9 && abs(points[0].y - 0.5) < 1e-9)
        #expect(abs(points[1].x - 0.5) < 1e-9 && abs(points[1].y - 0.8) < 1e-9)
    }

    /// Без требования ориентиров кадр уходит дальше без лица.
    @Test func noLandmarksWithoutRequirement() throws {
        let analyzer = FaceLandmarksAnalyzer(next: nil)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
        let out = analyzer.analyze(VideoFrame(pixelBuffer: try #require(buffer)), requirements: [])
        #expect(out.face == nil)
    }
}
