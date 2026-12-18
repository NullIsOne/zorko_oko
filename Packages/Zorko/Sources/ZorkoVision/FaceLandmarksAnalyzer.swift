import CoreImage
import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Глаза и рот самого крупного лица (`VNDetectFaceLandmarksRequest`) для мягкой приватности. Считает на своей
/// очереди не чаще 15 раз в секунду, кадр не ждёт: к кадру прикладываются последние ориентиры (`FaceTrack`:
/// держатся и сглаживаются между запусками, гаснут плавно только после 0,5 с подряд без лица). Работает, только
/// когда эффекты просят `.faceLandmarks`. Лицо сначала ищется в вырезке вокруг прошлого лица (`headRegion`);
/// не нашлось — в том же запуске по всему кадру.
///
/// Стоит перед следующим анализатором (положение головы, маска людей) и передаёт кадр ему.
public final class FaceLandmarksAnalyzer: FrameAnalyzer, @unchecked Sendable {
    public static let minimumInterval: TimeInterval = 1.0 / 15
    /// Область поиска — рамка прошлого лица, увеличенная во столько раз (голова успевает сдвинуться за запуск).
    public static let regionScale: CGFloat = 2

    /// Следующий анализатор цепочки.
    public let next: FrameAnalyzer?
    private let queue = DispatchQueue(label: "zorko.landmarks", qos: .userInteractive)
    private let lock = NSLock()
    // Под `lock`.
    private var busy = false
    private var lastStartedAt: TimeInterval = -.infinity
    private var track = FaceTrack()
    /// Рамка прошлого лица в долях кадра (Vision, начало внизу слева) — только на очереди анализа.
    private var lastFaceBox: CGRect?

    public init(next: FrameAnalyzer?) {
        self.next = next
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        var result = frame
        if requirements.contains(.faceLandmarks) {
            start(frame.pixelBuffer)
            let now = ProcessInfo.processInfo.systemUptime
            result.face = lock.withLock { track.current(now: now) }
        } else {
            lock.withLock { track.reset() }
        }
        return next?.analyze(result, requirements: requirements) ?? result
    }

    /// Где искать лицо: рамка прошлого лица, увеличенная в `regionScale` раз и обрезанная по кадру; nil — по всему кадру.
    public static func headRegion(around face: CGRect?) -> CGRect? {
        guard let face, face.width > 0, face.height > 0 else {
            return nil
        }
        let width = face.width * regionScale, height = face.height * regionScale
        let region = CGRect(x: face.midX - width / 2, y: face.midY - height / 2, width: width, height: height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return region.isNull || region.width >= 0.95 && region.height >= 0.95 ? nil : region
    }

    /// Рамка из результата по вырезке (Vision даёт её в долях вырезки) → доли всего кадра.
    public static func fullFrameRect(_ box: CGRect, in region: CGRect?) -> CGRect {
        guard let region else {
            return box
        }
        return CGRect(x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
                      width: box.width * region.width, height: box.height * region.height)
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
        // Сначала вырезка вокруг прошлого лица (быстрее), не нашлось — весь кадр в этом же запуске.
        var found = Self.region(of: pixelBuffer, around: lastFaceBox).flatMap { detect(pixelBuffer, in: $0) }
        if found == nil {
            found = detect(pixelBuffer, in: nil)
        }
        lastFaceBox = found?.box
        let features = found.flatMap { Self.features($0.face, box: $0.box) }
        lock.withLock {
            busy = false
            track.update(features, now: ProcessInfo.processInfo.systemUptime)
        }
    }

    /// Самое крупное лицо в вырезке `region` (доли кадра) или во всём кадре; рамка — в долях всего кадра.
    func detect(_ pixelBuffer: CVPixelBuffer, in region: CGRect?) -> (face: VNFaceObservation, box: CGRect)? {
        let request = VNDetectFaceLandmarksRequest()
        let handler: VNImageRequestHandler
        if let region {
            // Своя вырезка: результаты Vision тогда точно в долях вырезки.
            let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer)), height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
            let pixels = CGRect(x: region.minX * width, y: region.minY * height, width: region.width * width,
                                height: region.height * height)
            let image = CIImage(cvPixelBuffer: pixelBuffer).cropped(to: pixels)
                .transformed(by: CGAffineTransform(translationX: -pixels.minX, y: -pixels.minY))
            handler = VNImageRequestHandler(ciImage: image, options: [:])
        } else {
            handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        }
        do {
            try handler.perform([request])
        } catch {
            Self.log.error("landmarks failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let face = request.results?.max(by: { area($0) < area($1) }), face.landmarks != nil else {
            return nil
        }
        return (face, Self.fullFrameRect(face.boundingBox, in: region))
    }

    /// Вырезка вокруг прошлого лица, выровненная по целым пикселям, в долях кадра; nil — искать по всему кадру.
    static func region(of pixelBuffer: CVPixelBuffer, around face: CGRect?) -> CGRect? {
        guard let region = headRegion(around: face) else {
            return nil
        }
        let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer)), height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        let pixels = CGRect(x: region.minX * width, y: region.minY * height, width: region.width * width,
                            height: region.height * height).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard pixels.width >= 32, pixels.height >= 32 else {
            return nil
        }
        return CGRect(x: pixels.minX / width, y: pixels.minY / height, width: pixels.width / width,
                      height: pixels.height / height)
    }

    func area(_ face: VNFaceObservation) -> CGFloat {
        face.boundingBox.width * face.boundingBox.height
    }

    /// `box` — рамка лица в долях всего кадра (с учётом области поиска).
    static func features(_ face: VNFaceObservation, box: CGRect) -> FaceFeatures? {
        guard let landmarks = face.landmarks,
              let leftEye = landmarks.leftEye?.normalizedPoints,
              let rightEye = landmarks.rightEye?.normalizedPoints,
              let lips = landmarks.outerLips?.normalizedPoints
        else {
            return nil
        }
        return FaceFeatures(leftEye: imagePoints(leftEye, faceBox: box),
                            rightEye: imagePoints(rightEye, faceBox: box),
                            lips: imagePoints(lips, faceBox: box))
    }
}
