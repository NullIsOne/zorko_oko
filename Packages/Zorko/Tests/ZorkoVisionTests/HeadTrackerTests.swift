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

    /// Поиск — только вокруг прошлого лица: рамка вдвое больше, обрезана по кадру; лица не было — весь кадр.
    @Test func searchRegionAroundLastFace() throws {
        #expect(FaceLandmarksAnalyzer.headRegion(around: nil) == nil)
        let region = try #require(FaceLandmarksAnalyzer.headRegion(around: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)))
        #expect(abs(region.minX - 0.3) < 1e-9 && abs(region.width - 0.4) < 1e-9)
        let edge = try #require(FaceLandmarksAnalyzer.headRegion(around: CGRect(x: 0, y: 0.7, width: 0.2, height: 0.3)))
        #expect(edge.minX == 0 && edge.maxY == 1)
        // Лицо на весь кадр — смысла сужать нет.
        #expect(FaceLandmarksAnalyzer.headRegion(around: CGRect(x: 0, y: 0, width: 0.8, height: 0.8)) == nil)
    }

    /// Рамка в долях области поиска → доли кадра.
    @Test func regionResultToFullFrame() {
        let region = CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)
        let box = FaceLandmarksAnalyzer.fullFrameRect(CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.4), in: region)
        #expect(abs(box.minX - 0.4) < 1e-9 && abs(box.minY - 0.45) < 1e-9)
        #expect(abs(box.width - 0.2) < 1e-9 && abs(box.height - 0.2) < 1e-9)
        #expect(FaceLandmarksAnalyzer.fullFrameRect(box, in: nil) == box)
    }

    func face(x: CGFloat) -> FaceFeatures {
        FaceFeatures(leftEye: [CGPoint(x: x, y: 0.6)], rightEye: [CGPoint(x: x + 0.1, y: 0.6)],
                     lips: [CGPoint(x: x + 0.05, y: 0.4)])
    }

    /// Пропуск запуска (или нескольких) не гасит глаза и рот; гаснут только после 0,5 с подряд без лица и плавно,
    /// появляются тоже плавно.
    @Test func missedRunsDoNotBlink() throws {
        var track = FaceTrack()
        track.update(face(x: 0.4), now: 0)
        #expect(try #require(track.current(now: 0.05)).opacity < 1)
        track.update(face(x: 0.4), now: 0.067)
        track.update(nil, now: 0.133)
        track.update(nil, now: 0.2)
        #expect(try #require(track.current(now: 0.25)).opacity == 1)
        #expect(try #require(track.current(now: 0.5)).opacity == 1)
        let fading = try #require(track.current(now: 0.067 + FaceTrack.holdTime + 0.1))
        #expect(fading.opacity > 0 && fading.opacity < 1)
        #expect(track.current(now: 0.067 + FaceTrack.holdTime + FaceTrack.fadeOut + 0.01) == nil)
    }

    /// Точки сглаживаются между запусками; резкий прыжок лица — сразу на новое место.
    @Test func pointsAreSmoothed() throws {
        var track = FaceTrack()
        track.update(face(x: 0.4), now: 0)
        track.update(face(x: 0.42), now: 0.067)
        let smooth = try #require(track.current(now: 0.07)).leftEye[0].x
        #expect(smooth > 0.4 && smooth < 0.42)
        track.update(face(x: 0.8), now: 0.133)
        #expect(abs(try #require(track.current(now: 0.14)).leftEye[0].x - 0.8) < 1e-9)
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
