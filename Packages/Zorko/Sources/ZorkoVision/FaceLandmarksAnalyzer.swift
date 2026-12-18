import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Глаза и рот самого крупного лица (`VNDetectFaceLandmarksRequest`) для мягкой приватности. Считает на своей
/// очереди не чаще 15 раз в секунду, кадр не ждёт: к кадру прикладываются последние ориентиры, если им меньше
/// `staleAfter`. Работает, только когда эффекты просят `.faceLandmarks`.
///
/// Стоит перед следующим анализатором (положение головы, маска людей) и передаёт кадр ему.
public final class FaceLandmarksAnalyzer: FrameAnalyzer, @unchecked Sendable {
    public static let minimumInterval: TimeInterval = 1.0 / 15
    public static let staleAfter: TimeInterval = 0.4

    /// Следующий анализатор цепочки.
    public let next: FrameAnalyzer?
    private let queue = DispatchQueue(label: "zorko.landmarks", qos: .userInteractive)
    private let lock = NSLock()
    // Под `lock`.
    private var busy = false
    private var lastStartedAt: TimeInterval = -.infinity
    private var latest: FaceFeatures?
    private var latestAt: TimeInterval = -.infinity

    public init(next: FrameAnalyzer?) {
        self.next = next
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        var result = frame
        if requirements.contains(.faceLandmarks) {
            start(frame.pixelBuffer)
            let now = ProcessInfo.processInfo.systemUptime
            result.face = lock.withLock { now - latestAt < Self.staleAfter ? latest : nil }
        } else {
            lock.withLock { latest = nil }
        }
        return next?.analyze(result, requirements: requirements) ?? result
    }

    /// Точки области лица (в долях рамки лица) → доли кадра.
    public static func imagePoints(_ points: [CGPoint], faceBox: CGRect) -> [CGPoint] {
        points.map { CGPoint(x: faceBox.minX + $0.x * faceBox.width, y: faceBox.minY + $0.y * faceBox.height) }
    }
}

// MARK: - Private

private extension FaceLandmarksAnalyzer {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "vision")

    func start(_ pixelBuffer: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let go = lock.withLock { () -> Bool in
            guard !busy, now - lastStartedAt >= Self.minimumInterval else {
                return false
            }
            busy = true
            lastStartedAt = now
            return true
        }
        guard go else {
            return
        }
        nonisolated(unsafe) let buffer = pixelBuffer
        queue.async { [weak self] in
            self?.detect(buffer)
        }
    }

    func detect(_ pixelBuffer: CVPixelBuffer) {
        let request = VNDetectFaceLandmarksRequest()
        do {
            try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]).perform([request])
        } catch {
            Self.log.error("landmarks failed: \(error.localizedDescription, privacy: .public)")
        }
        let face = request.results?.max { area($0) < area($1) }
        let features = face.flatMap(Self.features)
        lock.withLock {
            busy = false
            if let features {
                latest = features
                latestAt = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    func area(_ face: VNFaceObservation) -> CGFloat {
        face.boundingBox.width * face.boundingBox.height
    }

    static func features(_ face: VNFaceObservation) -> FaceFeatures? {
        guard let landmarks = face.landmarks,
              let leftEye = landmarks.leftEye?.normalizedPoints,
              let rightEye = landmarks.rightEye?.normalizedPoints,
              let lips = landmarks.outerLips?.normalizedPoints
        else {
            return nil
        }
        let box = face.boundingBox
        return FaceFeatures(leftEye: imagePoints(leftEye, faceBox: box),
                            rightEye: imagePoints(rightEye, faceBox: box),
                            lips: imagePoints(lips, faceBox: box))
    }
}
