import CoreGraphics
import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Есть ли человек перед камерой — для «Скоро вернусь». Vision ищет людей (`VNDetectHumanRectanglesRequest`,
/// верх тела) и лица (`VNDetectFaceRectanglesRequest`) на своей очереди не чаще `minimumInterval` (5 раз
/// в секунду), кадр его не ждёт. С глубиной (Kinect) человек засчитывается, только если он ближе `maximumDistance`:
/// люди в телевизоре или за окном «здесь» не делают.
///
/// Работает, только пока включено «Скоро вернусь» (`isEnabled`). Стоит в цепочке анализаторов и передаёт кадр
/// дальше без изменений.
public final class PresenceDetector: FrameAnalyzer, @unchecked Sendable {
    /// Результат одного распознавания.
    public struct Observation: Equatable, Sendable {
        /// Человек есть.
        public var present: Bool
        /// Рамка, по которой решено (0…1, начало слева сверху); nil — никого.
        public var box: CGRect?
        /// Время кадра (часы детектора), с.
        public var time: TimeInterval

        public init(present: Bool, box: CGRect?, time: TimeInterval) {
            self.present = present
            self.box = box
            self.time = time
        }
    }

    /// Распознавание людей на кадре: рамки (0…1, начало слева сверху). Подставляется в тестах.
    public typealias Recognizer = @Sendable (CVPixelBuffer) -> [CGRect]

    private static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "presence")

    private let next: FrameAnalyzer?
    private let recognize: Recognizer
    private let clock: @Sendable () -> TimeInterval
    private let queue = DispatchQueue(label: "zorko.presence", qos: .utility)
    private let lock = NSLock()
    // Под `lock`.
    private var busy = false
    private var lastStartedAt: TimeInterval = -.infinity
    private var lockedEnabled = false
    private var lockedOnObservation: (@Sendable (Observation) -> Void)?

    public static let minimumInterval: TimeInterval = 0.2
    /// Дальше этого (по глубине Kinect) человек не считается: он не за столом.
    public static let maximumDistance = 2.5
    /// Рамки меньше этой доли кадра не считаются (люди на заднем плане, на фото на стене).
    public static let minimumArea = 0.01

    public convenience init(next: FrameAnalyzer?) {
        self.init(next: next, recognize: PresenceDetector.visionRecognizer) { ProcessInfo.processInfo.systemUptime }
    }

    /// `recognize` и `clock` — для тестов.
    init(next: FrameAnalyzer?, recognize: @escaping Recognizer, clock: @escaping @Sendable () -> TimeInterval) {
        self.next = next
        self.recognize = recognize
        self.clock = clock
    }

    /// Включено «Скоро вернусь» с автоматикой. Выключено — Vision не запускается.
    public var isEnabled: Bool {
        get { lock.withLock { lockedEnabled } }
        set { lock.withLock { lockedEnabled = newValue } }
    }

    /// Каждое распознавание; вызывается на очереди детектора.
    public var onObservation: (@Sendable (Observation) -> Void)? {
        get { lock.withLock { lockedOnObservation } }
        set { lock.withLock { lockedOnObservation = newValue } }
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        startIfDue(frame)
        return next?.analyze(frame, requirements: requirements) ?? frame
    }

    /// Дождаться текущего распознавания (для тестов).
    func waitUntilIdle() {
        queue.sync {}
    }

    /// Решение по рамкам и глубине: самая крупная рамка не меньше `minimumArea`, а с глубиной — ещё и ближе
    /// `maximumDistance` (медиана глубины в середине рамки).
    static func decide(boxes: [CGRect], depth: DepthFrame?, time: TimeInterval) -> Observation {
        let candidates = boxes.filter { $0.width * $0.height >= minimumArea }
            .sorted { $0.width * $0.height > $1.width * $1.height }
        for box in candidates {
            guard let depth else {
                return Observation(present: true, box: box, time: time)
            }
            if let distance = medianDistance(in: box, depth: depth), distance <= maximumDistance {
                return Observation(present: true, box: box, time: time)
            }
        }
        return Observation(present: false, box: nil, time: time)
    }

    /// Медиана глубины в средней трети рамки, м; nil — данных нет.
    static func medianDistance(in box: CGRect, depth: DepthFrame) -> Double? {
        let inner = box.insetBy(dx: box.width / 3, dy: box.height / 3)
        let minX = max(Int(inner.minX * Double(depth.width)), 0), maxX = min(Int(inner.maxX * Double(depth.width)), depth.width)
        let minY = max(Int(inner.minY * Double(depth.height)), 0), maxY = min(Int(inner.maxY * Double(depth.height)), depth.height)
        guard minX < maxX, minY < maxY else {
            return nil
        }
        var values: [UInt16] = []
        values.reserveCapacity((maxX - minX) * (maxY - minY))
        for y in minY ..< maxY {
            for x in minX ..< maxX where depth[x, y] != DepthFrame.noValue {
                values.append(depth[x, y])
            }
        }
        guard !values.isEmpty else {
            return nil
        }
        values.sort()
        return Double(values[values.count / 2]) / 1000
    }

    /// Vision: верх тела и лица, рамки в координатах кадра сверху вниз.
    public static let visionRecognizer: Recognizer = { pixelBuffer in
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = true
        let faces = VNDetectFaceRectanglesRequest()
        do {
            try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]).perform([humans, faces])
        } catch {
            log.error("vision failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
        let observations: [VNDetectedObjectObservation] = (humans.results ?? []) + (faces.results ?? [])
        return observations.filter { $0.confidence >= 0.5 }.map { observation in
            let box = observation.boundingBox
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
    }
}

// MARK: - Private

private extension PresenceDetector {
    func startIfDue(_ frame: VideoFrame) {
        let now = clock()
        let start = lock.withLock { () -> Bool in
            guard lockedEnabled, !busy, now - lastStartedAt >= Self.minimumInterval else {
                return false
            }
            busy = true
            lastStartedAt = now
            return true
        }
        guard start else {
            return
        }
        let input = PresenceInput(pixelBuffer: frame.pixelBuffer, depth: frame.depth)
        queue.async { [self] in
            let observation = Self.decide(boxes: recognize(input.pixelBuffer), depth: input.depth, time: now)
            let callback = lock.withLock { () -> (@Sendable (Observation) -> Void)? in
                busy = false
                return lockedOnObservation
            }
            callback?(observation)
        }
    }
}

/// Кадр для очереди детектора: буфер только читается.
private struct PresenceInput: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    let depth: DepthFrame?
}
