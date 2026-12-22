import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Свайп раскрытой ладонью на синтетике (15 Гц, подставное время).
@Suite(.timeLimit(.minutes(1))) struct SwipeTests {
    static let rate = 15.0
    let aspect = 4.0 / 3
    let body = SyntheticHands.body(depth: 1.0)
    let inZone = 0.7
    let atBody = 0.95

    /// Ладонь (или `hand`) идёт по прямой от `from` до `to` за `seconds`, затем стоит `rest` секунд.
    func move(_ recognizer: inout GestureRecognizer, from: CGPoint, to: CGPoint, seconds: Double, rest: Double = 0.3,
              start: Double = 0, depth: Double? = nil,
              hand: (CGPoint) -> HandPose = { SyntheticHands.palm(wrist: $0, depth: 0.7) }) -> [String] {
        let moving = Int((seconds * Self.rate).rounded())
        let total = moving + Int((rest * Self.rate).rounded())
        return (0 ... total).flatMap { index -> [String] in
            let progress = min(Double(index) / Double(moving), 1)
            let wrist = CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress)
            var pose = hand(wrist)
            if let depth {
                pose.depth = depth
            }
            let step = recognizer.process(HandsObservation(time: start + Double(index) / Self.rate, hands: [pose],
                                                           body: body, aspect: aspect))
            return step.events.map(\.candidate.label)
        }
    }

    /// Ладонь в кадре влево — свайп вправо (у пользователя), вправо — влево; «5» на свайпе не срабатывает.
    @Test func bothDirections() {
        var recognizer = GestureRecognizer()
        #expect(move(&recognizer, from: CGPoint(x: 0.7, y: 0.75), to: CGPoint(x: 0.35, y: 0.75), seconds: 0.4) == ["➡️"])
        var other = GestureRecognizer()
        #expect(move(&other, from: CGPoint(x: 0.3, y: 0.75), to: CGPoint(x: 0.65, y: 0.75), seconds: 0.3) == ["⬅️"])
    }

    /// Медленно, коротко, по диагонали, вне зоны или кулаком — не свайп.
    @Test func notSwipes() {
        let left = CGPoint(x: 0.3, y: 0.75), right = CGPoint(x: 0.7, y: 0.75)
        var slow = GestureRecognizer()
        #expect(!move(&slow, from: right, to: left, seconds: 1.5).contains("➡️"))
        var short = GestureRecognizer()
        #expect(move(&short, from: CGPoint(x: 0.6, y: 0.75), to: CGPoint(x: 0.45, y: 0.75), seconds: 0.3).isEmpty)
        var diagonal = GestureRecognizer()
        #expect(move(&diagonal, from: CGPoint(x: 0.65, y: 0.9), to: CGPoint(x: 0.35, y: 0.45), seconds: 0.4).isEmpty)
        var outside = GestureRecognizer()
        #expect(move(&outside, from: right, to: left, seconds: 0.4, depth: atBody).isEmpty)
        var fist = GestureRecognizer()
        #expect(move(&fist, from: right, to: left, seconds: 0.4) { SyntheticHands.fist(wrist: $0, depth: 0.7) }.isEmpty)
    }

    /// Кадры с явным временем: ладонь в точке или nil — руки нет.
    func frames(_ recognizer: inout GestureRecognizer, _ frames: [(Double, CGPoint?)]) -> [String] {
        frames.flatMap { time, point -> [String] in
            let hands = point.map { [SyntheticHands.palm(wrist: $0, depth: inZone)] } ?? []
            let step = recognizer.process(HandsObservation(time: time, hands: hands, body: body, aspect: aspect))
            return step.events.map(\.candidate.label)
        }
    }

    /// Как на записи 15:28: на быстром свайпе рука пропала на кадр и появилась на 0,27 ширины кадра дальше
    /// (0,45 высоты) — свайп засчитан, путь не оборвался.
    @Test func dropoutJumpKeepsSwipe() {
        var recognizer = GestureRecognizer()
        let labels = frames(&recognizer, [
            (0, CGPoint(x: 0.6, y: 0.75)), (0.1, CGPoint(x: 0.55, y: 0.75)), (0.2, nil),
            (0.3, CGPoint(x: 0.28, y: 0.78)), (0.4, nil), (0.5, nil),
        ])
        #expect(labels == ["➡️"])
    }

    /// Ладонь стоит в `xs[0]`, затем идёт по `xs` шагами по `step` секунд и пропадает.
    func path(_ xs: [Double], step: Double) -> [(Double, CGPoint?)] {
        let still = Array(repeating: xs[0], count: 2) + xs
        return still.enumerated().map { (Double($0.offset) * step, CGPoint(x: $0.element, y: 0.75)) }
            + (1 ... 3).map { (Double(still.count - 1 + $0) * step, nil) }
    }

    /// Быстрая ладонь засчитывается с меньшего пути: около 0,2 ширины кадра за 0,16 с (после сглаживания) — свайп,
    /// тот же путь за 0,4 с — нет.
    @Test func fastSwipeNeedsLessDistance() {
        var fast = GestureRecognizer()
        #expect(frames(&fast, path([0.4, 0.52, 0.645], step: 0.08)) == ["⬅️"])
        var slow = GestureRecognizer()
        #expect(!frames(&slow, path([0.4, 0.52, 0.645], step: 0.2)).contains("⬅️"))
    }

    /// Ладонь ушла за край кадра в конце движения — свайп с пути около 0,17; тот же путь без края или ладонь,
    /// долго стоявшая у края, — нет.
    @Test func exitThroughEdge() {
        var right = GestureRecognizer()
        #expect(frames(&right, path([0.72, 0.81, 0.93], step: 0.1)) == ["⬅️"])
        var left = GestureRecognizer()
        #expect(frames(&left, path([0.28, 0.19, 0.07], step: 0.1)) == ["➡️"])
        var middle = GestureRecognizer()
        #expect(frames(&middle, path([0.52, 0.61, 0.73], step: 0.1)).isEmpty)
        var resting = GestureRecognizer()
        #expect(!frames(&resting, path([0.72, 0.81] + Array(repeating: 0.93, count: 12), step: 0.1)).contains("⬅️"))
    }

    /// Ладонь перескочила на место другой руки за один кадр (вторая рука ушла из зоны) — не свайп.
    @Test func handoverToOtherPalmIsNotSwipe() {
        var recognizer = GestureRecognizer()
        let labels = frames(&recognizer, [
            (0, CGPoint(x: 0.3, y: 0.75)), (0.1, CGPoint(x: 0.3, y: 0.75)), (0.2, CGPoint(x: 0.3, y: 0.75)),
            (0.3, CGPoint(x: 0.69, y: 0.75)), (0.4, CGPoint(x: 0.69, y: 0.75)), (0.5, nil),
        ])
        #expect(labels.isEmpty)
    }

    /// Пауза 1 с после свайпа в любую сторону: обратный ход руки через 0,5 с не срабатывает, следующий свайп
    /// через 1,6 с — срабатывает.
    @Test func cooldown() {
        let left = CGPoint(x: 0.3, y: 0.75), right = CGPoint(x: 0.7, y: 0.75)
        var recognizer = GestureRecognizer()
        var labels = move(&recognizer, from: right, to: left, seconds: 0.3, rest: 0)
        labels += move(&recognizer, from: left, to: right, seconds: 0.3, rest: 0, start: 0.5)
        #expect(labels == ["➡️"])
        labels += move(&recognizer, from: right, to: left, seconds: 0.3, rest: 0, start: 1.8)
        #expect(labels == ["➡️", "➡️"])
    }

    /// Выключенный свайп не срабатывает; ладонь на месте — по-прежнему «5».
    @Test func disabledSwipeAndSteadyPalm() {
        var configuration = GestureConfiguration()
        configuration.enabled.remove(.swipeRight)
        var recognizer = GestureRecognizer(configuration: configuration)
        let labels = move(&recognizer, from: CGPoint(x: 0.7, y: 0.75), to: CGPoint(x: 0.35, y: 0.75), seconds: 0.4)
        #expect(!labels.contains("➡️"))
        var steady = GestureRecognizer()
        let still = CGPoint(x: 0.5, y: 0.75)
        #expect(move(&steady, from: still, to: still, seconds: 0.1, rest: 1) == ["5"])
    }

    /// Ладонь, которая плывёт по кадру дольше удержания, — «рука движется», а не «5».
    @Test func driftingPalmIsNotFive() {
        var recognizer = GestureRecognizer()
        // 0,375 ширины кадра в секунду: для свайпа медленно (0,225 за 0,6 с), за удержание — больше допустимого сдвига.
        let steps = (0 ..< 16).map { index in
            let wrist = CGPoint(x: 0.3 + Double(index) * 0.025, y: 0.75 - Double(index) * 0.005)
            return recognizer.process(HandsObservation(time: Double(index) / Self.rate,
                                                       hands: [SyntheticHands.palm(wrist: wrist, depth: inZone)],
                                                       body: body, aspect: aspect))
        }
        #expect(steps.flatMap(\.events).map(\.candidate.label).isEmpty)
        #expect(steps.last?.block == .moving)
    }
}
