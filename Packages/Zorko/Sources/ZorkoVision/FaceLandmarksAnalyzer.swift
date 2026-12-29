import CoreImage
import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Рамка самого крупного лица из одного запуска Vision — для осанки.
public struct FaceObservation: Sendable {
    /// Время запуска (часы анализатора), с.
    public var time: TimeInterval
    /// Рамка в долях кадра (Vision, начало внизу слева); nil — лица нет.
    public var box: CGRect?
    public var frameSize: CGSize
    /// Глубина того же кадра (Kinect).
    public var depth: DepthFrame?

    public init(time: TimeInterval, box: CGRect?, frameSize: CGSize, depth: DepthFrame? = nil) {
        self.time = time
        self.box = box
        self.frameSize = frameSize
        self.depth = depth
    }
}

/// Глаза и рот самого крупного лица (`VNDetectFaceLandmarksRequest`) для мягкой приватности и мимика для аватара
/// (`AvatarRigTrack`, с Kinect поворот головы уточняется по глубине). Считает на своей
/// очереди не чаще 15 раз в секунду, кадр не ждёт: к кадру прикладываются последние ориентиры (`FaceTrack`:
/// держатся и сглаживаются между запусками, гаснут плавно только после 0,5 с подряд без лица). Работает, только
/// когда эффекты просят `.faceLandmarks` или `.avatarRig`. Лицо сначала ищется в вырезке вокруг прошлого лица (`headRegion`);
/// не нашлось — в том же запуске по всему кадру.
///
/// Рамку лица слушает осанка (`onObservation`, 2 раза в секунду): из того же запуска, что для эффектов, а если
/// эффектам лицо не нужно — запрос идёт только с этой частотой.
///
/// Стоит перед следующим анализатором (положение головы, маска людей) и передаёт кадр ему.
public final class FaceLandmarksAnalyzer: FrameAnalyzer, @unchecked Sendable {
    public static let minimumInterval: TimeInterval = 1.0 / 15
    /// Как часто рамка лица отдаётся в `onObservation`.
    public static let observationInterval: TimeInterval = 0.5
    /// Область поиска — рамка прошлого лица, увеличенная во столько раз (голова успевает сдвинуться за запуск).
    public static let regionScale: CGFloat = 2

    /// Лицо в вырезке (доли кадра) или во всём кадре (nil); рамка — в долях всего кадра. Подставляется в тестах.
    typealias Detector = @Sendable (CVPixelBuffer, CGRect?) -> DetectedFace?

    struct DetectedFace {
        var box: CGRect
        var features: FaceFeatures?
        /// Точки для мимики аватара.
        var points: FacePoints?
    }

    /// Следующий анализатор цепочки.
    public let next: FrameAnalyzer?
    private let detector: Detector
    private let clock: @Sendable () -> TimeInterval
    private let queue = DispatchQueue(label: "zorko.landmarks", qos: .userInteractive)
    private let lock = NSLock()
    // Под `lock`.
    private var busy = false
    private var lastStartedAt: TimeInterval = -.infinity
    private var track = FaceTrack()
    private var rigTrack = AvatarRigTrack()
    private var lastObservedAt: TimeInterval = -.infinity
    private var lockedOnObservation: (@Sendable (FaceObservation) -> Void)?
    /// Рамка прошлого лица в долях кадра (Vision, начало внизу слева) — только на очереди анализа.
    private var lastFaceBox: CGRect?

    public convenience init(next: FrameAnalyzer?) {
        self.init(next: next, detector: FaceLandmarksAnalyzer.visionDetector) { ProcessInfo.processInfo.systemUptime }
    }

    /// `detector` и `clock` — для тестов.
    init(next: FrameAnalyzer?, detector: @escaping Detector, clock: @escaping @Sendable () -> TimeInterval) {
        self.next = next
        self.detector = detector
        self.clock = clock
    }

    /// Рамка лица 2 раза в секунду; вызывается на очереди анализа. nil — никто не слушает, и ради рамки Vision
    /// не запускается.
    public var onObservation: (@Sendable (FaceObservation) -> Void)? {
        get { lock.withLock { lockedOnObservation } }
        set { lock.withLock { lockedOnObservation = newValue } }
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        var result = frame
        let wantsFeatures = requirements.contains(.faceLandmarks), wantsRig = requirements.contains(.avatarRig)
        start(frame, wantsFeatures: wantsFeatures || wantsRig)
        let now = clock()
        lock.withLock {
            if wantsFeatures {
                result.face = track.current(now: now)
            } else {
                track.reset()
            }
            if wantsRig {
                result.avatarRig = rigTrack.current(now: now)
            } else {
                rigTrack.reset()
            }
        }
        return next?.analyze(result, requirements: requirements) ?? result
    }

    /// Дождаться текущего запуска (для тестов).
    func waitUntilIdle() {
        queue.sync {}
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

    /// Запуск Vision, если пора: для эффектов — 15 раз в секунду, только для осанки — 2 раза.
    func start(_ frame: VideoFrame, wantsFeatures: Bool) {
        let now = clock()
        let run = lock.withLock { () -> (go: Bool, observer: (@Sendable (FaceObservation) -> Void)?) in
            let observer = now - lastObservedAt >= Self.observationInterval ? lockedOnObservation : nil
            // Эффектам лицо нужно — осанка ждёт их ближайшего запуска, лишнего не делает.
            let due = wantsFeatures ? now - lastStartedAt >= Self.minimumInterval : observer != nil
            guard !busy, due else {
                return (false, nil)
            }
            busy = true
            lastStartedAt = now
            if observer != nil {
                lastObservedAt = now
            }
            return (true, observer)
        }
        guard run.go else {
            return
        }
        nonisolated(unsafe) let buffer = frame.pixelBuffer
        let depth = frame.depth
        let size = CGSize(width: frame.width, height: frame.height)
        queue.async { [weak self] in
            let box = self?.detect(buffer, depth: depth)
            run.observer?(FaceObservation(time: now, box: box, frameSize: size, depth: depth))
        }
    }

    /// Рамка найденного лица; ориентиры уходят в `track`, мимика — в `rigTrack`.
    func detect(_ pixelBuffer: CVPixelBuffer, depth: DepthFrame?) -> CGRect? {
        // Сначала вырезка вокруг прошлого лица (быстрее), не нашлось — весь кадр в этом же запуске.
        var found = Self.region(of: pixelBuffer, around: lastFaceBox).flatMap { detector(pixelBuffer, $0) }
        if found == nil {
            found = detector(pixelBuffer, nil)
        }
        lastFaceBox = found?.box
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let measures = found?.points.flatMap { FaceMeasures($0, size: size) }
        let pose = measures.flatMap { face in depth.flatMap { FaceDepthPose($0, box: face.box) } }
        lock.withLock {
            busy = false
            let now = clock()
            track.update(found?.features, now: now)
            rigTrack.update(measures, depth: pose, now: now)
        }
        return found?.box
    }

    /// Самое крупное лицо в вырезке `region` (доли кадра) или во всём кадре; рамка — в долях всего кадра.
    static let visionDetector: Detector = { pixelBuffer, region in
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
            log.error("landmarks failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let face = request.results?.max(by: { area($0) < area($1) }), face.landmarks != nil else {
            return nil
        }
        let box = fullFrameRect(face.boundingBox, in: region)
        return DetectedFace(box: box, features: features(face, box: box), points: points(face, box: box))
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

    static func area(_ face: VNFaceObservation) -> CGFloat {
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

    static func points(_ face: VNFaceObservation, box: CGRect) -> FacePoints? {
        guard let landmarks = face.landmarks else {
            return nil
        }
        func region(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            imagePoints(region?.normalizedPoints ?? [], faceBox: box)
        }
        // Кончик носа — самая нижняя точка спинки (в осях лица это её конец).
        return FacePoints(box: box, leftEye: region(landmarks.leftEye), rightEye: region(landmarks.rightEye),
                          leftPupil: region(landmarks.leftPupil).first, rightPupil: region(landmarks.rightPupil).first,
                          leftBrow: region(landmarks.leftEyebrow), rightBrow: region(landmarks.rightEyebrow),
                          innerLips: region(landmarks.innerLips), nose: region(landmarks.noseCrest).min { $0.y < $1.y })
    }
}
