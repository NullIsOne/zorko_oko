import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// «Бургер в руках» и «что-то на ладошке» на синтетике (15 Гц, подставное время).
@Suite(.timeLimit(.minutes(1))) struct HeldGestureTests: RecognizerRun {
    /// Бургер срабатывает один раз и держится; размер — расстояние между ладонями, место — между ними.
    @Test func burgerHoldsWithSize() throws {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, seconds: 2) { _ in SyntheticHands.burger(span: 1.6, depth: inZone) }
        #expect(labels(steps) == ["🍔"])
        let held = try #require(steps.last?.held)
        #expect(held.gesture == .burger)
        #expect(abs((held.size ?? 0) - 0.24) < 0.03)
        #expect(abs(held.position.x - 0.5) < 0.03)
        var wide = GestureRecognizer()
        let wider = run(&wide, seconds: 1) { _ in SyntheticHands.burger(span: 2.6, depth: inZone) }
        #expect((wider.last?.held?.size ?? 0) > (held.size ?? 0) * 1.4)
    }

    /// Руки сводят к бургеру: пока зазор меняется, удержание начинается заново, и бургер срабатывает, когда руки
    /// остановились; руки, быстро сходящиеся друг к другу (к хлопку), бургера не дают, хотя середина между ними
    /// стоит на месте.
    @Test func burgerWaitsForHandsToSettle() throws {
        var forming = GestureRecognizer()
        let steps = run(&forming, seconds: 1.5) { index in
            SyntheticHands.burger(span: max(2.8 - Double(index) * 0.12, 1.6), depth: inZone)
        }
        #expect(labels(steps) == ["🍔"])
        // Зазор 1,6 с десятого кадра (0,67 с); срабатывание — не раньше, чем через удержание после этого.
        let fired = try #require(steps.first { !$0.events.isEmpty })
        #expect(fired.time >= 0.6 + GestureConfiguration.defaultHoldTime - 0.1)
        var closing = GestureRecognizer()
        let fast = run(&closing, seconds: 1) { index in
            SyntheticHands.burger(span: max(3 - Double(index) * 0.3, 0.9), depth: inZone)
        }
        #expect(!labels(fast).contains("🍔") || (fast.first { !$0.events.isEmpty }?.time ?? 0) >= 0.45 + 0.3)
    }

    /// Не бургер: руки слишком далеко или на разной высоте; ладони к камере — счёт; кончики указательных сведены —
    /// не бургер (сердечко); сердечко — сердечко.
    @Test func burgerIsDistinct() {
        var far = GestureRecognizer()
        #expect(!labels(run(&far, seconds: 1) { _ in SyntheticHands.burger(span: 4, depth: inZone) }).contains("🍔"))
        var uneven = GestureRecognizer()
        let shifted = { (_: Int) -> [HandPose] in
            var hands = SyntheticHands.burger(depth: self.inZone)
            hands[1].points = hands[1].points.map { BodyPoint(x: $0.x, y: $0.y - 0.2, confidence: $0.confidence) }
            return hands
        }
        #expect(!labels(run(&uneven, seconds: 1, hands: shifted)).contains("🍔"))
        var count = GestureRecognizer()
        let palms = [0.38, 0.62].map { SyntheticHands.counting(3, wrist: CGPoint(x: $0, y: 0.75), depth: inZone) }
        #expect(labels(run(&count, seconds: 1) { _ in palms }) == ["6"])
        var touching = GestureRecognizer()
        let closed = { (_: Int) -> [HandPose] in
            var hands = SyntheticHands.burger(depth: self.inZone)
            let tip = BodyPoint(x: 0.5, y: 0.6, confidence: 0.9)
            hands[0][.indexTip] = tip
            hands[1][.indexTip] = tip
            return hands
        }
        #expect(!labels(run(&touching, seconds: 1, hands: closed)).contains("🍔"))
        var heart = GestureRecognizer()
        #expect(labels(run(&heart, seconds: 1) { _ in SyntheticHands.heart(depth: self.inZone) }) == ["🫶"])
    }

    /// Ладонь вверх срабатывает и держится, а предмет следует за рукой; выключили — предмета нет.
    @Test func palmItemFollowsHand() throws {
        var recognizer = GestureRecognizer()
        let still = run(&recognizer, seconds: 1) { _ in [SyntheticHands.palmUp(depth: inZone)] }
        #expect(labels(still) == ["🫴"])
        let startX = try #require(still.last?.held?.position.x)
        let moving = run(&recognizer, seconds: 1, start: 1) { index in
            [SyntheticHands.palmUp(wrist: CGPoint(x: 0.55 - Double(index) * 0.01, y: 0.72), depth: inZone)]
        }
        #expect(labels(moving).isEmpty)
        #expect(moving.allSatisfy { $0.held?.gesture == .palmItem })
        #expect(try #require(moving.last?.held?.position.x) < startX - 0.1)
        #expect(abs((moving.last?.held?.size ?? 0) - 0.15) < 0.03)

        var configuration = GestureConfiguration()
        configuration.enabled.remove(.palmItem)
        var off = GestureRecognizer(configuration: configuration)
        #expect(!labels(run(&off, seconds: 1) { _ in [SyntheticHands.palmUp(depth: inZone)] }).contains("🫴"))
    }

    /// Сторона ладони не важна: тыльная вверх — тоже предмет (Vision путает руки у лежащей ладони, и по точкам
    /// сторону не отличить). Наклонённая ладонь — не предмет, причина в шаге; почти горизонтальная — предмет;
    /// ладонь, стоящая к камере, — «5» без причины.
    @Test func palmSideAndTilt() {
        var back = GestureRecognizer()
        let backHand = SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, wrist: CGPoint(x: 0.55, y: 0.72),
                                           size: 0.15, rotation: -90, chirality: .right, mirrored: true, depth: inZone, side: 0.6)
        #expect(labels(run(&back, seconds: 1) { _ in [backHand] }) == ["🫴"])
        var tilted = GestureRecognizer()
        let tiltedSteps = run(&tilted, seconds: 1) { _ in [SyntheticHands.palmUp(tilt: 50, depth: inZone)] }
        #expect(!labels(tiltedSteps).contains("🫴"))
        #expect(tiltedSteps.last?.palmBlock == .tilted)
        var slight = GestureRecognizer()
        #expect(labels(run(&slight, seconds: 1) { _ in [SyntheticHands.palmUp(tilt: 15, depth: inZone)] }) == ["🫴"])
        var upright = GestureRecognizer()
        let uprightSteps = run(&upright, seconds: 1) { _ in [SyntheticHands.palm(depth: inZone)] }
        #expect(labels(uprightSteps) == ["5"])
        #expect(uprightSteps.last?.palmBlock == nil)
    }

    /// Ладонь вверх внизу кадра (запись 16:53): Vision через кадр теряет точки ладони или видит три пальца — предмет
    /// всё равно появляется.
    @Test func palmUpLowInFrame() {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, seconds: 1) { index in
            var hand = SyntheticHands.palmUp(wrist: CGPoint(x: 0.55, y: 0.85), depth: inZone)
            switch index % 4 {
            case 1: hand[.middleMCP] = .missing
            case 3: hand = SyntheticHands.hand(fingers: [true, true, true, false], thumb: .folded,
                                               wrist: CGPoint(x: 0.55, y: 0.85), size: 0.15, rotation: -90,
                                               chirality: .right, depth: inZone, side: 0.3)
            default: break
            }
            return [hand]
        }
        #expect(labels(steps) == ["🫴"])
    }

    /// Ладонь вверх поднимают на ходу (запись 17:03): удержание, начатое в движении, начинается заново, и предмет
    /// появляется, когда рука остановилась.
    @Test func palmUpAfterMoving() {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, seconds: 1.5) { index in
            let y = max(0.85 - Double(index) * 0.03, 0.55)
            return [SyntheticHands.palmUp(wrist: CGPoint(x: 0.55, y: y), depth: inZone)]
        }
        #expect(labels(steps) == ["🫴"])
        let fired = steps.first { !$0.events.isEmpty }
        #expect(fired.map { $0.events[0].candidate.position.y < 0.65 } == true)
    }

    /// Цифры — только стоящая рука: наклон 30° от вертикали — «5»; 50° и лежащая ладонь (вверх тыльной стороной
    /// или почти горизонтально) — не счёт.
    @Test func countNeedsUprightHand() {
        func palm(rotation: Double) -> HandPose {
            SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, size: 0.15, rotation: rotation,
                                chirality: .right, depth: inZone)
        }
        var leaning = GestureRecognizer()
        #expect(labels(run(&leaning, seconds: 1) { _ in [palm(rotation: -30)] }) == ["5"])
        var between = GestureRecognizer()
        #expect(labels(run(&between, seconds: 1) { _ in [palm(rotation: -50)] }).isEmpty)
        var lying = GestureRecognizer()
        #expect(labels(run(&lying, seconds: 1) { _ in [palm(rotation: -88)] }).isEmpty)
        var back = GestureRecognizer()
        #expect(!labels(run(&back, seconds: 1) { _ in [SyntheticHands.palmUp(backUp: true, depth: inZone)] }).contains("5"))
    }

    /// Удобная низкая ладонь вверх под камерой (запись 17:30): в кадре видна во всю площадь, пальцы от себя смотрят
    /// в кадре вверх, Vision назвал руку не той. По плоскости ладони (нормаль 25° и 35° от вертикали) — лежит: предмет,
    /// не «5». Та же поза тыльной стороной — тоже предмет. Без глубины точек не понять — ничего.
    @Test func lowPalmUpUnderCameraByPlane() {
        func hand(chirality: HandPose.Chirality, mirrored: Bool = false) -> HandPose {
            SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, wrist: CGPoint(x: 0.42, y: 0.85),
                                size: 0.15, chirality: chirality, mirrored: mirrored, along: 0.75)
        }
        for (chirality, mirrored) in [(HandPose.Chirality.left, false), (.right, false), (.right, true)] {
            var recognizer = GestureRecognizer()
            let pose = SyntheticHands.onPlane(hand(chirality: chirality, mirrored: mirrored), normalTilt: 25, depth: inZone)
            #expect(labels(run(&recognizer, seconds: 1) { _ in [pose] }) == ["🫴"])
        }
        var flat = GestureRecognizer()
        let level = SyntheticHands.onPlane(hand(chirality: .left), normalTilt: 35, depth: inZone)
        #expect(labels(run(&flat, seconds: 1) { _ in [level] }) == ["🫴"])
        var without = GestureRecognizer()
        var bare = hand(chirality: .left)
        bare.depth = inZone
        #expect(!labels(run(&without, seconds: 1) { _ in [bare] }).contains("🫴"))
    }

    /// Вертикальная ладонь лицом к камере (нормаль горизонтальна): пальцы вверх — «5», пальцы вбок — ничего;
    /// наклон между лежит и стоит — не предмет.
    @Test func verticalPalmByPlane() {
        let up = SyntheticHands.onPlane(SyntheticHands.palm(), normalTilt: 85, depth: inZone)
        var five = GestureRecognizer()
        #expect(labels(run(&five, seconds: 1) { _ in [up] }) == ["5"])
        let sideways = SyntheticHands.onPlane(
            SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, wrist: CGPoint(x: 0.6, y: 0.7),
                                size: 0.15, rotation: -90, chirality: .right), normalTilt: 85, depth: inZone)
        var side = GestureRecognizer()
        #expect(labels(run(&side, seconds: 1) { _ in [sideways] }).isEmpty)
        let between = SyntheticHands.onPlane(SyntheticHands.palmUp(), normalTilt: 48, depth: inZone)
        var tilted = GestureRecognizer()
        let steps = run(&tilted, seconds: 1) { _ in [between] }
        #expect(labels(steps).isEmpty)
        #expect(steps.last?.palmBlock == .tilted)
    }

    /// Стоящая «5», а глубина кончиков промахнулась мимо пальцев в стену (на 1,5 м дальше ладони): это «5», не предмет.
    @Test func standingPalmWithStrayTipDepthIsFive() {
        var recognizer = GestureRecognizer()
        let palm = SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, size: 0.15, chirality: .right,
                                       depth: inZone, tipDepth: inZone + 1.5)
        #expect(labels(run(&recognizer, seconds: 1) { _ in [palm] }) == ["5"])
    }

    /// Ладонь вверх пальцами к камере, камера ниже руки: в кадре пальцы короткие и смотрят вверх, как у «5». С глубиной
    /// кончиков (на 12 см ближе) — лежит, предмет; без глубины не понять — ни предмета, ни «5».
    @Test func lyingPalmLookingUprightIsNotFive() {
        func hand(tipDepth: Double?) -> HandPose {
            SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, size: 0.3, chirality: .right,
                                depth: inZone, along: 0.25, tipDepth: tipDepth)
        }
        var withDepth = GestureRecognizer()
        #expect(labels(run(&withDepth, seconds: 1) { _ in [hand(tipDepth: inZone - 0.12)] }) == ["🫴"])
        var without = GestureRecognizer()
        #expect(labels(run(&without, seconds: 1) { _ in [hand(tipDepth: nil)] }).isEmpty)
    }

    /// Пальцы к камере, камера выше руки: в кадре пальцы короткие и смотрят вниз — лежит ли ладонь, решает
    /// глубина кончиков (на 12 см ближе ладони); без неё ладонь «стоит пальцами вниз».
    @Test func fingersTowardCameraNeedDepth() {
        func hand(tipDepth: Double?) -> HandPose {
            SyntheticHands.hand(fingers: [true, true, true, true], thumb: .extended, size: 0.5, rotation: 180,
                                chirality: .right, depth: inZone, along: 0.11, tipDepth: tipDepth)
        }
        var withDepth = GestureRecognizer()
        #expect(labels(run(&withDepth, seconds: 1) { _ in [hand(tipDepth: inZone - 0.12)] }) == ["🫴"])
        var without = GestureRecognizer()
        #expect(!labels(run(&without, seconds: 1) { _ in [hand(tipDepth: nil)] }).contains("🫴"))
    }
}
