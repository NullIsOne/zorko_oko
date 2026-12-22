import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Формы руки на синтетических позах: каждая распознаётся, похожие не путаются, размер и наклон не мешают.
@Suite(.timeLimit(.minutes(1))) struct HandShapeTests {
    let aspect = 4.0 / 3

    func kind(_ hand: HandPose) -> HandShape.Kind? {
        HandShape.classify(hand, aspect: aspect)?.kind
    }

    @Test func eachShape() {
        #expect(kind(SyntheticHands.thumbsUp()) == .thumbsUp)
        #expect(kind(SyntheticHands.victory()) == .victory)
        #expect(kind(SyntheticHands.palm()) == .openPalm)
        #expect(kind(SyntheticHands.fist()) == .fist)
        #expect(kind(SyntheticHands.counting(1)) == .pointing)
    }

    /// Похожие формы: кулак с большим пальцем вбок — не 👍; ладонь пальцами вбок — тоже ладонь;
    /// ✌️ с отставленным большим — это «3», а не ✌️; четыре пальца без большого — тоже ладонь (Vision часто
    /// видит большой прижатым).
    @Test func similarShapesDoNotMix() {
        let sideThumb = SyntheticHands.hand(fingers: [false, false, false, false], thumb: .side)
        #expect(kind(sideThumb) == .other)
        #expect(kind(SyntheticHands.palm(rotation: 90)) == .openPalm)
        let threeFingers = SyntheticHands.hand(fingers: [true, true, false, false], thumb: .extended)
        #expect(kind(threeFingers) == .other)
        #expect(HandShape.classify(threeFingers, aspect: aspect)?.count == 3)
        #expect(kind(SyntheticHands.counting(4)) == .openPalm)
        #expect(HandShape.classify(SyntheticHands.counting(4), aspect: aspect)?.count == 4)
        // 👍 вниз (большой палец смотрит вниз) — не 👍.
        #expect(kind(SyntheticHands.hand(fingers: [false, false, false, false], thumb: .side, rotation: 90)) == .other)
    }

    /// ✌️ — только ладонью к камере. Тыльной стороной (у правой руки большой палец с другой стороны, у левой —
    /// наоборот) или ребром те же два пальца — «2». Рука неизвестна — ✌️ по пальцам.
    @Test(arguments: [-20.0, 0, 20])
    func victoryNeedsPalmTowardCamera(tilt: Double) {
        for (chirality, mirrored) in [(HandPose.Chirality.right, false), (.left, true)] {
            let palm = SyntheticHands.victory(rotation: tilt, chirality: chirality, mirrored: mirrored)
            let back = SyntheticHands.victory(rotation: tilt, chirality: chirality, mirrored: !mirrored)
            #expect(kind(palm) == .victory)
            #expect(HandShape.palmFacing(palm, aspect: aspect).map { $0 >= HandShape.palmTowardCamera } == true)
            #expect(kind(back) == .other)
            #expect(HandShape.classify(back, aspect: aspect)?.count == 2)
            #expect(HandShape.palmFacing(back, aspect: aspect).map { $0 < 0 } == true)
        }
        // Ребром: рука сжата по ширине кадра, основания пальцев почти на одной линии с запястьем.
        var edge = SyntheticHands.victory(rotation: tilt, chirality: .right)
        let wristX = edge[.wrist].x
        edge.points = edge.points.map { BodyPoint(x: wristX + ($0.x - wristX) * 0.05, y: $0.y, confidence: $0.confidence) }
        #expect(HandShape.classify(edge, aspect: aspect)?.count == 2)
        #expect(kind(edge) == .other)
        #expect(kind(SyntheticHands.victory(rotation: tilt, mirrored: true)) == .victory)
    }

    /// Счёт 1–5 обеими руками и обеими сторонами, с прижатым и отставленным большим пальцем. Ладонью к камере
    /// большой считается, как виден. Тыльной стороной прижатый большой закрыт ладонью и Vision дорисовывает его
    /// отставленным, поэтому при 1–3 пальцах он не считается; при четырёх отставленный большой — «5».
    @Test(arguments: [HandPose.Chirality.right, .left], [true, false])
    func countingBothSides(chirality: HandPose.Chirality, palmSide: Bool) {
        // Правая рука без отражения — ладонью к камере, левая — тыльной стороной.
        let mirrored = (chirality == .right) != palmSide
        for fingers in 1 ... 4 {
            for thumbOut in [false, true] {
                let hand = SyntheticHands.hand(fingers: (0 ..< 4).map { $0 < fingers }, thumb: thumbOut ? .extended : .folded,
                                               chirality: chirality, mirrored: mirrored)
                let facing = HandShape.palmFacing(hand, aspect: aspect) ?? 0
                #expect(palmSide ? facing >= HandShape.palmTowardCamera : facing <= HandShape.backTowardCamera)
                let thumbCounts = thumbOut && (palmSide || fingers == 4)
                #expect(HandShape.classify(hand, aspect: aspect)?.count == fingers + (thumbCounts ? 1 : 0),
                        "\(chirality) \(palmSide ? "ладонь" : "тыл") пальцев \(fingers) большой \(thumbOut)")
            }
        }
    }

    /// Разные размеры (далеко и близко) и наклоны до 25° — та же форма.
    @Test(arguments: [0.06, 0.12, 0.25], [-25.0, 0, 25])
    func sizeAndTilt(size: Double, tilt: Double) {
        #expect(kind(SyntheticHands.thumbsUp(size: size, tilt: tilt)) == .thumbsUp)
        #expect(kind(SyntheticHands.victory(size: size, rotation: tilt)) == .victory)
        #expect(kind(SyntheticHands.palm(size: size, rotation: tilt)) == .openPalm)
        #expect(kind(SyntheticHands.fist(size: size, rotation: tilt)) == .fist)
        for count in 0 ... 5 {
            #expect(HandShape.classify(SyntheticHands.counting(count, size: size, rotation: tilt), aspect: aspect)?.count == count)
        }
    }

    /// Широкий кадр (16:9) — те же формы: расстояния по x и y сравниваются в одной мере.
    @Test func wideFrame() {
        let wide = 16.0 / 9
        #expect(HandShape.classify(SyntheticHands.thumbsUp(aspect: wide), aspect: wide)?.kind == .thumbsUp)
        #expect(HandShape.classify(SyntheticHands.victory(aspect: wide), aspect: wide)?.kind == .victory)
    }

    /// Без запястья формы нет.
    @Test func missingWrist() {
        var hand = SyntheticHands.palm()
        hand[.wrist] = .missing
        #expect(HandShape.classify(hand, aspect: aspect) == nil)
    }
}
