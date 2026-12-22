import CoreGraphics
import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Руки и плечи в кадре — для жестов. Vision ищет до двух рук (`VNDetectHumanHandPoseRequest`) и тело
/// (`VNDetectHumanBodyPoseRequest`, плечи, шея, нос) на своей очереди не чаще `minimumInterval` (15 раз
/// в секунду); пока прошлый запрос идёт, кадры его не ждут и пропускаются. С глубиной Kinect к руке добавляется
/// глубина ладони, к телу — глубина торса: по ним решает активная зона.
///
/// Работает, только когда в требованиях есть `.hands` (включены жесты). К кадру прикладывается последний
/// результат (`VideoFrame.hands`, `VideoFrame.body`), каждое распознавание уходит в `onObservation`.
public final class HandPoseAnalyzer: FrameAnalyzer, @unchecked Sendable {
    /// Руки и тело одного кадра без глубины, точки в долях кадра сверху вниз. Подставляется в тестах.
    public struct Detection: Sendable, Equatable {
        public var hands: [HandPose]
        public var body: BodyAnchors?

        public init(hands: [HandPose], body: BodyAnchors?) {
            self.hands = hands
            self.body = body
        }
    }

    public typealias Recognizer = @Sendable (CVPixelBuffer) -> Detection

    public static let defaultMinimumInterval: TimeInterval = 1.0 / 15
    /// Точки руки и тела с меньшей уверенностью считаются ненайденными.
    public static let minimumPointConfidence = 0.3
    /// Доля точек торса ближе его глубины (см. `withDepth`).
    public static let torsoDepthPercentile = 0.7

    public let next: FrameAnalyzer?

    private let recognize: Recognizer
    private let clock: @Sendable () -> TimeInterval
    private let minimumInterval: TimeInterval
    private let queue = DispatchQueue(label: "zorko.hands", qos: .userInitiated)
    private let lock = NSLock()
    // Под `lock`.
    private var busy = false
    private var lastStartedAt: TimeInterval = -.infinity
    private var generation = 0
    private var latest: HandsObservation?
    private var runs = 0
    private var durations: [TimeInterval] = []
    private var lockedOnObservation: (@Sendable (HandsObservation) -> Void)?
    // Только на потоке обработки.
    private var wasRequested = false

    public convenience init(next: FrameAnalyzer?) {
        self.init(next: next, minimumInterval: Self.defaultMinimumInterval, recognize: Self.visionRecognizer) {
            ProcessInfo.processInfo.systemUptime
        }
    }

    /// `recognize` и `clock` — для тестов.
    init(next: FrameAnalyzer?, minimumInterval: TimeInterval, recognize: @escaping Recognizer,
         clock: @escaping @Sendable () -> TimeInterval) {
        self.next = next
        self.minimumInterval = minimumInterval
        self.recognize = recognize
        self.clock = clock
    }

    /// Каждое распознавание; вызывается на очереди анализатора.
    public var onObservation: (@Sendable (HandsObservation) -> Void)? {
        get { lock.withLock { lockedOnObservation } }
        set { lock.withLock { lockedOnObservation = newValue } }
    }

    /// Средняя длительность распознавания за последние запуски, мс (для замеров).
    public var averageMilliseconds: Double {
        lock.withLock {
            durations.isEmpty ? 0 : durations.reduce(0, +) / Double(durations.count) * 1000
        }
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        var result = frame
        if requirements.contains(.hands) {
            wasRequested = true
            startIfDue(frame)
            if let latest = lock.withLock({ latest }) {
                result.hands = latest.hands
                result.body = latest.body
            }
        } else if wasRequested {
            wasRequested = false
            lock.withLock {
                generation += 1
                latest = nil
            }
        }
        return next?.analyze(result, requirements: requirements) ?? result
    }

    /// Кадр датчика жестов (Kinect в фоне, пока в звонок идёт вебка): только распознавание с той же частотой,
    /// результат уходит в `onObservation`; дальше по цепочке кадр не идёт. С потока устройства.
    public func analyzeInBackground(_ frame: VideoFrame) {
        startIfDue(frame)
    }

    /// Сколько раз запускалось распознавание (для тестов).
    var runCount: Int {
        lock.withLock { runs }
    }

    /// Дождаться текущего распознавания (для тестов).
    func waitUntilIdle() {
        queue.sync {}
    }

    /// Точка Vision (доли, начало слева снизу) → доли кадра сверху вниз; `mirrored` — превью зеркальное.
    public static func framePoint(_ normalized: CGPoint, confidence: Double, mirrored: Bool = false) -> BodyPoint {
        guard confidence >= minimumPointConfidence else {
            return .missing
        }
        return BodyPoint(x: mirrored ? 1 - normalized.x : normalized.x, y: 1 - normalized.y, confidence: confidence)
    }

    /// Глубина ладони и торса из карты глубины, совмещённой с кадром.
    /// Ладонь — медиана в квадратах вокруг запястья и середины ладони (сторона — половина ладони, но не меньше
    /// 3 точек глубины): так в замер не попадают фон между пальцами и сами пальцы. Кончики пальцев — медиана
    /// в маленьких квадратах (шестая часть ладони, не меньше 3 точек) вокруг найденных кончиков кроме большого;
    /// такими же квадратами — запястье и костяшки указательного и мизинца (плоскость ладони). Торс — по
    /// прямоугольнику под плечами (без краёв), 70-й процентиль: рука перед грудью ближе тела и закрывает часть торса,
    /// а медиана при этом съехала бы на руку.
    public static func withDepth(_ detection: Detection, depth: DepthFrame?, aspect: Double) -> Detection {
        guard let depth else {
            return detection
        }
        var result = detection
        let minimumSide = 3 / Double(depth.width)
        for index in result.hands.indices {
            let hand = result.hands[index]
            let side = max(hand.palmSize(aspect: aspect) / 2, minimumSide)
            let centers = [hand[.wrist].cgPoint, hand.palmCenter]
            let squares = centers.map { CGRect(x: $0.x - side / 2, y: $0.y - side / 2, width: side, height: side) }
            result.hands[index].depth = depth.medianMeters(in: squares)
            let tipSide = max(hand.palmSize(aspect: aspect) / 6, minimumSide)
            let tips = [HandPose.Joint.indexTip, .middleTip, .ringTip, .littleTip].map { hand[$0] }.filter(\.isFound)
            let tipSquares = tips.map { CGRect(x: $0.x - tipSide / 2, y: $0.y - tipSide / 2, width: tipSide, height: tipSide) }
            result.hands[index].tipDepth = tipSquares.isEmpty ? nil : depth.medianMeters(in: tipSquares)
            result.hands[index].palmPlane = palmPlane(of: hand, depth: depth, side: tipSide)
        }
        if let torso = result.body?.torso {
            result.body?.depth = depth.percentileMeters(in: [torso.insetBy(dx: torso.width * 0.1, dy: 0)],
                                                        fraction: torsoDepthPercentile)
        }
        return result
    }

    /// Vision: до двух рук и самое крупное тело, точки в долях кадра сверху вниз.
    public static let visionRecognizer: Recognizer = { pixelBuffer in
        let handsRequest = VNDetectHumanHandPoseRequest()
        handsRequest.maximumHandCount = 2
        let bodyRequest = VNDetectHumanBodyPoseRequest()
        do {
            try VisionLock.perform.withLock {
                try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]).perform([handsRequest, bodyRequest])
            }
        } catch {
            log.error("vision failed: \(error.localizedDescription, privacy: .public)")
            return Detection(hands: [], body: nil)
        }
        let hands = (handsRequest.results ?? []).compactMap(hand(from:))
        let bodies = (bodyRequest.results ?? []).compactMap(body(from:))
        return Detection(hands: hands, body: bodies.max { $0.shoulderWidth < $1.shoulderWidth })
    }
}

// MARK: - Private

private extension HandPoseAnalyzer {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")

    /// Точки Vision в порядке `HandPose.Joint`.
    static let handJointNames: [VNHumanHandPoseObservation.JointName] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    static func hand(from observation: VNHumanHandPoseObservation) -> HandPose? {
        guard let recognized = try? observation.recognizedPoints(.all) else {
            return nil
        }
        let points = handJointNames.map { name -> BodyPoint in
            guard let point = recognized[name] else {
                return .missing
            }
            return framePoint(point.location, confidence: Double(point.confidence))
        }
        let chirality: HandPose.Chirality = switch observation.chirality {
        case .left: .left
        case .right: .right
        default: .unknown
        }
        return HandPose(points: points, confidence: Double(observation.confidence), chirality: chirality)
    }

    /// Глубина запястья и костяшек указательного и мизинца — медиана в квадрате со стороной `side` вокруг каждой.
    static func palmPlane(of hand: HandPose, depth: DepthFrame, side: Double) -> PalmPlaneDepth? {
        func around(_ joint: HandPose.Joint) -> Double? {
            let point = hand[joint]
            guard point.isFound else {
                return nil
            }
            return depth.medianMeters(in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
        }
        let plane = PalmPlaneDepth(wrist: around(.wrist), indexKnuckle: around(.indexMCP),
                                   littleKnuckle: around(.littleMCP))
        return plane == PalmPlaneDepth() ? nil : plane
    }

    static func body(from observation: VNHumanBodyPoseObservation) -> BodyAnchors? {
        guard let recognized = try? observation.recognizedPoints(.all) else {
            return nil
        }
        func point(_ name: VNHumanBodyPoseObservation.JointName) -> BodyPoint {
            guard let point = recognized[name] else {
                return .missing
            }
            return framePoint(point.location, confidence: Double(point.confidence))
        }
        let arms = BodyArms(leftWrist: point(.leftWrist), rightWrist: point(.rightWrist),
                            leftElbow: point(.leftElbow), rightElbow: point(.rightElbow))
        let body = BodyAnchors(leftShoulder: point(.leftShoulder), rightShoulder: point(.rightShoulder),
                               neck: point(.neck), nose: point(.nose), arms: arms)
        return body.center == nil ? nil : body
    }

    func startIfDue(_ frame: VideoFrame) {
        let now = clock()
        let started: Int? = lock.withLock {
            guard !busy, now - lastStartedAt >= minimumInterval else {
                return nil
            }
            busy = true
            lastStartedAt = now
            runs += 1
            return generation
        }
        guard let started else {
            return
        }
        let input = HandsInput(pixelBuffer: frame.pixelBuffer, depth: frame.depth,
                               aspect: Double(frame.width) / Double(max(frame.height, 1)))
        queue.async { [self] in
            let began = ProcessInfo.processInfo.systemUptime
            let detection = Self.withDepth(recognize(input.pixelBuffer), depth: input.depth, aspect: input.aspect)
            let duration = ProcessInfo.processInfo.systemUptime - began
            let observation = HandsObservation(time: now, hands: detection.hands, body: detection.body,
                                               aspect: input.aspect)
            let callback = lock.withLock { () -> (@Sendable (HandsObservation) -> Void)? in
                busy = false
                durations.append(duration)
                if durations.count > 30 {
                    durations.removeFirst()
                }
                guard started == generation else {
                    return nil
                }
                latest = observation
                return lockedOnObservation
            }
            callback?(observation)
        }
    }
}

/// Кадр для очереди анализатора: буфер только читается.
private struct HandsInput: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    let depth: DepthFrame?
    let aspect: Double
}
