import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Распознаватель на синтетических позах с подставным временем (15 Гц, как анализатор).
@Suite(.timeLimit(.minutes(1))) struct GestureRecognizerTests {
    static let rate = 15.0
    let aspect = 4.0 / 3
    /// Тело в метре от камеры; рука «в зоне» — на 30 см ближе, «вне зоны» — у тела.
    let body = SyntheticHands.body(depth: 1.0)
    let inZone = 0.7
    let atBody = 0.95

    /// Прогон одной и той же позы `seconds` секунд с `start`; возвращает все шаги.
    func run(_ recognizer: inout GestureRecognizer, _ hands: [HandPose], seconds: Double, start: Double = 0,
             body: BodyAnchors?? = nil) -> [GestureStep] {
        let frames = Int((seconds * Self.rate).rounded())
        return (0 ..< frames).map { index in
            let observation = HandsObservation(time: start + Double(index) / Self.rate, hands: hands,
                                               body: body ?? self.body, aspect: aspect)
            return recognizer.process(observation)
        }
    }

    func events(_ steps: [GestureStep]) -> [GestureCandidate] {
        steps.flatMap(\.events).map(\.candidate)
    }

    func labels(_ steps: [GestureStep]) -> [String] {
        events(steps).map(\.label)
    }

    @Test func eachGestureFiresOnce() {
        let poses: [([HandPose], String)] = [
            ([SyntheticHands.thumbsUp(depth: inZone)], "👍"),
            ([SyntheticHands.victory(depth: inZone)], "✌️"),
            ([SyntheticHands.palm(depth: inZone)], "5"),
            (SyntheticHands.heart(depth: inZone), "🫶"),
            ([SyntheticHands.counting(3, depth: inZone)], "3"),
        ]
        for (hands, label) in poses {
            var recognizer = GestureRecognizer()
            // Держим 3 секунды: срабатывает один раз, держание серию не даёт.
            let steps = run(&recognizer, hands, seconds: 3)
            #expect(labels(steps) == [label], "\(label)")
            #expect(steps.last?.held?.label == label)
        }
    }

    /// Кулак и пустой кадр ничего не включают.
    @Test func fistAndNothing() {
        var recognizer = GestureRecognizer()
        #expect(events(run(&recognizer, [SyntheticHands.fist(depth: inZone)], seconds: 2)).isEmpty)
        #expect(events(run(&recognizer, [], seconds: 2, start: 2)).isEmpty)
    }

    /// Рука у тела (не вынесена вперёд) не срабатывает; причина — вне зоны, и поза уходит в отказы.
    @Test func outOfZoneDoesNotFire() {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, [SyntheticHands.thumbsUp(depth: atBody)], seconds: 2)
        #expect(events(steps).isEmpty)
        #expect(steps.last?.block == .outOfZone(.notForward))
        #expect(steps.last?.pose?.gesture == .thumbsUp)
        let end = run(&recognizer, [], seconds: 0.5, start: 2)
        #expect(end.flatMap(\.rejections).map(\.reason) == [.outOfZone(.notForward)])
    }

    /// Без глубины ладони или тела зона не решает: жест не срабатывает.
    @Test func noDepthNoGesture() {
        var recognizer = GestureRecognizer()
        let noHandDepth = run(&recognizer, [SyntheticHands.thumbsUp()], seconds: 1)
        #expect(events(noHandDepth).isEmpty)
        #expect(noHandDepth.last?.block == .outOfZone(.noDepth))
        var other = GestureRecognizer()
        let noBody = run(&other, [SyntheticHands.thumbsUp(depth: inZone)], seconds: 1, body: .some(nil))
        #expect(events(noBody).isEmpty)
        #expect(noBody.last?.block == .outOfZone(.noBody))
    }

    /// Рука далеко сбоку от тела (сосед) — не своя.
    @Test func neighbourHandIsNotOwn() {
        var recognizer = GestureRecognizer()
        let body = SyntheticHands.body(center: CGPoint(x: 0.3, y: 0.55), width: 0.2, depth: 1.0)
        let steps = run(&recognizer, [SyntheticHands.thumbsUp(wrist: CGPoint(x: 0.95, y: 0.7), depth: inZone)],
                        seconds: 1, body: body)
        #expect(events(steps).isEmpty)
        #expect(steps.last?.block == .outOfZone(.notOwnHand))
    }

    /// Гистерезис 5 см: вошла на 20 см — держится и на 17 см; вошла на 17 см — не входит.
    @Test func zoneHysteresis() {
        let zone = DepthActiveZone()
        let hand = SyntheticHands.thumbsUp(depth: 0.83)
        #expect(zone.verdict(for: hand, body: body, aspect: aspect, wasInside: false) == .outside(.notForward))
        #expect(zone.verdict(for: hand, body: body, aspect: aspect, wasInside: true) == .inside)
        #expect(zone.verdict(for: SyntheticHands.thumbsUp(depth: 0.79), body: body, aspect: aspect, wasInside: false) == .inside)
        #expect(zone.verdict(for: SyntheticHands.thumbsUp(depth: 0.86), body: body, aspect: aspect, wasInside: true)
            == .outside(.notForward))
    }

    /// Поза короче удержания (0,4 с) не срабатывает и попадает в отказы как «не удержан».
    @Test func shortPoseDoesNotFire() {
        var recognizer = GestureRecognizer()
        let short = run(&recognizer, [SyntheticHands.victory(depth: inZone)], seconds: 0.2)
        let after = run(&recognizer, [SyntheticHands.fist(depth: inZone)], seconds: 1, start: 0.2)
        #expect(events(short + after).isEmpty)
        #expect(after.flatMap(\.rejections).map(\.reason) == [.notHeld])
        // Время удержания настраивается: с 0,1 с та же короткая поза срабатывает.
        var quick = GestureRecognizer(configuration: GestureConfiguration(holdTime: 0.1))
        #expect(labels(run(&quick, [SyntheticHands.victory(depth: inZone)], seconds: 0.2)) == ["✌️"])
    }

    /// Пропуск одного распознавания удержание не сбрасывает.
    @Test func dropoutKeepsHold() {
        var recognizer = GestureRecognizer()
        let hand = [SyntheticHands.thumbsUp(depth: inZone)]
        var steps = run(&recognizer, hand, seconds: 0.2)
        steps += run(&recognizer, [], seconds: 1 / Self.rate, start: 0.2)
        steps += run(&recognizer, hand, seconds: 0.2, start: 0.2 + 1 / Self.rate)
        #expect(labels(steps) == ["👍"])
    }

    /// Пауза 2 с: опустил и сразу снова показал — не срабатывает; через 2 с — срабатывает.
    @Test func cooldown() {
        var recognizer = GestureRecognizer()
        let hand = [SyntheticHands.thumbsUp(depth: inZone)]
        var steps = run(&recognizer, hand, seconds: 0.5)
        steps += run(&recognizer, [], seconds: 0.5, start: 0.5)
        let again = run(&recognizer, hand, seconds: 0.6, start: 1)
        #expect(again.last?.block == .cooldown)
        steps += again
        steps += run(&recognizer, [], seconds: 0.5, start: 1.6)
        steps += run(&recognizer, hand, seconds: 0.6, start: 2.1)
        #expect(labels(steps) == ["👍", "👍"])
        // Другой жест паузой не задет.
        var other = GestureRecognizer()
        var mixed = run(&other, hand, seconds: 0.5)
        mixed += run(&other, [SyntheticHands.victory(depth: inZone)], seconds: 0.5, start: 0.5)
        #expect(labels(mixed) == ["👍", "✌️"])
    }

    /// Сердечко — только двумя руками в зоне; одна рука из сердечка — не сердечко.
    @Test func heartNeedsBothHands() {
        let heart = SyntheticHands.heart(depth: inZone)
        var recognizer = GestureRecognizer()
        #expect(!labels(run(&recognizer, [heart[0]], seconds: 1)).contains("🫶"))
        var halfInZone = GestureRecognizer()
        var mixed = heart
        mixed[1].depth = atBody
        #expect(!labels(run(&halfInZone, mixed, seconds: 1)).contains("🫶"))
        var apart = GestureRecognizer()
        let spread = SyntheticHands.heart(depth: inZone, gap: 1.5)
        #expect(!labels(run(&apart, spread, seconds: 1)).contains("🫶"))
    }

    /// Счёт 1…10 на одной и двух руках; именованные жесты включены — у ✌️ и 👍 приоритет, ладонь — «5».
    @Test func countingOneToTen() {
        let onlyCount = GestureConfiguration(enabled: [.count])
        for count in 1 ... 10 {
            let left = min(count, 5), right = count - left
            var hands = [SyntheticHands.counting(left, wrist: CGPoint(x: 0.35, y: 0.75), depth: inZone)]
            if right > 0 {
                hands.append(SyntheticHands.counting(right, wrist: CGPoint(x: 0.65, y: 0.75), depth: inZone))
            }
            var recognizer = GestureRecognizer(configuration: onlyCount)
            #expect(labels(run(&recognizer, hands, seconds: 1)) == ["\(count)"], "\(count)")
        }
        var named = GestureRecognizer()
        #expect(labels(run(&named, [SyntheticHands.counting(2, depth: inZone)], seconds: 1)) == ["✌️"])
        var palm = GestureRecognizer()
        #expect(labels(run(&palm, [SyntheticHands.counting(5, depth: inZone)], seconds: 1)) == ["5"])
        var thumb = GestureRecognizer()
        #expect(labels(run(&thumb, [SyntheticHands.thumbsUp(depth: inZone)], seconds: 1)) == ["👍"])
        // Выключил ✌️ — два пальца показывают «2».
        var noVictory = GestureRecognizer(configuration: GestureConfiguration(enabled: Set(Gesture.allCases).subtracting([.victory])))
        #expect(labels(run(&noVictory, [SyntheticHands.counting(2, depth: inZone)], seconds: 1)) == ["2"])
        // Две ладони — 10.
        var two = GestureRecognizer()
        let palms = [SyntheticHands.palm(wrist: CGPoint(x: 0.35, y: 0.75), depth: inZone),
                     SyntheticHands.palm(wrist: CGPoint(x: 0.65, y: 0.75), depth: inZone)]
        #expect(labels(run(&two, palms, seconds: 1)) == ["10"])
    }

    /// Смена числа пальцев — новый жест: 1, 2, 3 подряд срабатывают каждый.
    @Test func countingSequence() {
        var recognizer = GestureRecognizer(configuration: GestureConfiguration(enabled: [.count]))
        var steps: [GestureStep] = []
        for (index, count) in [1, 2, 3].enumerated() {
            steps += run(&recognizer, [SyntheticHands.counting(count, depth: inZone)], seconds: 0.6, start: Double(index) * 0.6)
        }
        #expect(labels(steps) == ["1", "2", "3"])
    }

    /// Далёкая (маленькая) рука не считается, причина — «рука мала».
    @Test func tinyHand() {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, [SyntheticHands.thumbsUp(size: 0.03, depth: inZone)], seconds: 1)
        #expect(events(steps).isEmpty)
        #expect(steps.last?.block == .handTooSmall)
    }

    /// Плечи пропали (руки подняты — Vision их теряет) — тело помнится 10 с, жест срабатывает; дольше — нет тела.
    @Test func bodyMemory() {
        var recognizer = GestureRecognizer()
        var steps = run(&recognizer, [], seconds: 0.2)
        steps += run(&recognizer, [], seconds: 5, start: 0.2, body: .some(nil))
        steps += run(&recognizer, [SyntheticHands.thumbsUp(depth: inZone)], seconds: 0.6, start: 5.2, body: .some(nil))
        #expect(labels(steps) == ["👍"])
        let late = run(&recognizer, [SyntheticHands.victory(depth: inZone)], seconds: 1, start: 11, body: .some(nil))
        #expect(events(late).isEmpty)
        #expect(late.last?.block == .outOfZone(.noBody))
    }

    /// Рука перед грудью закрывает торс, и замер тела «приближается» к руке: такой замер не берётся, рука остаётся
    /// в зоне. Без руки впереди тело приближается (человек наклонился).
    @Test func handOverTorsoKeepsBodyDepth() {
        var recognizer = GestureRecognizer()
        var steps = run(&recognizer, [], seconds: 0.5)
        steps += run(&recognizer, [SyntheticHands.counting(3, depth: inZone)], seconds: 2, start: 0.5,
                     body: SyntheticHands.body(depth: 0.72))
        #expect(labels(steps) == ["3"])
        #expect(steps.last?.body?.depth == 1.0)
        let leaned = run(&recognizer, [], seconds: 2, start: 2.5, body: SyntheticHands.body(depth: 0.8))
        #expect(leaned.last?.body?.depth == 0.8)
    }

    /// Вторая рука при первой в зоне входит с выносом 10 см: 3 + 2 = 5. Одна такая рука — не в зоне.
    @Test func companionHandNeedsLessForward() {
        let onlyCount = GestureConfiguration(enabled: [.count])
        let near = 0.88
        var pair = GestureRecognizer(configuration: onlyCount)
        let hands = [SyntheticHands.counting(3, wrist: CGPoint(x: 0.35, y: 0.75), depth: inZone),
                     SyntheticHands.counting(2, wrist: CGPoint(x: 0.65, y: 0.75), depth: near)]
        #expect(labels(run(&pair, hands, seconds: 1)) == ["5"])
        var alone = GestureRecognizer(configuration: onlyCount)
        let steps = run(&alone, [hands[1]], seconds: 1)
        #expect(events(steps).isEmpty)
        #expect(steps.last?.block == .outOfZone(.notForward))
        let zone = DepthActiveZone()
        #expect(zone.verdict(for: hands[1], body: body, aspect: aspect, wasInside: false, companion: true) == .inside)
        #expect(zone.verdict(for: SyntheticHands.fist(depth: 0.92), body: body, aspect: aspect, wasInside: false, companion: true)
            == .outside(.notForward))
    }

    /// Сложенное сердечко Vision видит кулаками и часто без кончиков больших пальцев — это всё равно сердечко.
    @Test func heartWithoutThumbTips() {
        var hands = SyntheticHands.heart(depth: inZone)
        for index in hands.indices {
            hands[index][.thumbTip] = .missing
        }
        var recognizer = GestureRecognizer()
        #expect(labels(run(&recognizer, hands, seconds: 1)) == ["🫶"])
        // Большие пальцы найдены, но разведены — не сердечко.
        var apart = SyntheticHands.heart(depth: inZone)
        apart[0][.thumbTip] = BodyPoint(x: 0.1, y: 0.9)
        var other = GestureRecognizer()
        #expect(!labels(run(&other, apart, seconds: 1)).contains("🫶"))
    }

    /// Один большой палец (не вверх) или 👍 с кулаком — не «1»; 5 и большой палец на другой руке — «6».
    @Test func thumbsAloneDoNotCount() {
        let sideThumb = SyntheticHands.hand(fingers: [false, false, false, false], thumb: .side, depth: inZone)
        var single = GestureRecognizer()
        #expect(events(run(&single, [sideThumb], seconds: 1)).isEmpty)
        var withFist = GestureRecognizer()
        let thumbAndFist = [SyntheticHands.hand(fingers: [false, false, false, false], thumb: .side,
                                                wrist: CGPoint(x: 0.35, y: 0.75), depth: inZone),
                            SyntheticHands.fist(wrist: CGPoint(x: 0.65, y: 0.75), depth: inZone)]
        #expect(events(run(&withFist, thumbAndFist, seconds: 1)).isEmpty)
        var six = GestureRecognizer()
        let fivePlusThumb = [SyntheticHands.counting(5, wrist: CGPoint(x: 0.35, y: 0.75), depth: inZone),
                             SyntheticHands.thumbsUp(wrist: CGPoint(x: 0.65, y: 0.75), depth: inZone)]
        #expect(labels(run(&six, fivePlusThumb, seconds: 1)) == ["6"])
    }

    /// Рука ребром к камере не считается (пальцы заслоняют друг друга); та же рука ладонью — «2». ✌️ тыльной
    /// стороной — тоже «2», ладонью — ✌️. У 👍 запоминается, куда смотрят согнутые пальцы.
    @Test func palmSideDecides() {
        let facing = SyntheticHands.hand(fingers: [true, true, false, false], thumb: .extended, chirality: .right,
                                         depth: inZone)
        var edge = facing
        let wristX = edge[.wrist].x
        edge.points = edge.points.map { BodyPoint(x: wristX + ($0.x - wristX) * 0.05, y: $0.y, confidence: $0.confidence) }
        var edgeOn = GestureRecognizer()
        #expect(events(run(&edgeOn, [edge], seconds: 1)).isEmpty)
        var palm = GestureRecognizer()
        #expect(labels(run(&palm, [facing], seconds: 1)) == ["3"])
        // Та же рука тыльной стороной: «отставленный» большой — дорисованный Vision, счёт «2».
        var backCount = GestureRecognizer()
        let backSide = SyntheticHands.hand(fingers: [true, true, false, false], thumb: .extended, chirality: .right,
                                           mirrored: true, depth: inZone)
        #expect(labels(run(&backCount, [backSide], seconds: 1)) == ["2"])

        var victory = GestureRecognizer()
        #expect(labels(run(&victory, [SyntheticHands.victory(chirality: .left, mirrored: true, depth: inZone)],
                           seconds: 1)) == ["✌️"])
        var back = GestureRecognizer()
        #expect(labels(run(&back, [SyntheticHands.victory(chirality: .left, depth: inZone)], seconds: 1)) == ["2"])

        var thumbs = GestureRecognizer()
        #expect(events(run(&thumbs, [SyntheticHands.thumbsUp(depth: inZone)], seconds: 1)).map(\.knucklesLeft)
            == [true])
        var mirrored = GestureRecognizer()
        #expect(events(run(&mirrored, [SyntheticHands.thumbsUp(mirrored: true, depth: inZone)], seconds: 1))
            .map(\.knucklesLeft) == [false])
    }

    /// Опущенная вторая рука вне зоны (кулак, большой палец отставлен) не прибавляет к позе и пальцам превью,
    /// пока первая рука в зоне.
    @Test func restingHandDoesNotAddToPose() {
        var recognizer = GestureRecognizer()
        let shown = SyntheticHands.counting(3, wrist: CGPoint(x: 0.35, y: 0.7), depth: inZone)
        let resting = SyntheticHands.hand(fingers: [false, false, false, false], thumb: .extended,
                                          wrist: CGPoint(x: 0.65, y: 0.9), depth: atBody)
        let steps = run(&recognizer, [shown, resting], seconds: 1)
        #expect(steps.last?.pose?.label == "3")
        #expect(steps.last?.fingerCount == 3)
        #expect(labels(steps) == ["3"])
    }

    /// Покадровый прогон: `pose(index)` — руки в кадре `index`.
    func runFrames(_ recognizer: inout GestureRecognizer, count: Int, start: Double = 0,
                   pose: (Int) -> [HandPose]) -> [GestureStep] {
        (0 ..< count).map { index in
            recognizer.process(HandsObservation(time: start + Double(index) / Self.rate, hands: pose(index), body: body,
                                                aspect: aspect))
        }
    }

    /// Тройка тыльной стороной, у которой через кадр Vision теряет сустав безымянного: палец остаётся
    /// разогнутым, срабатывает одна «3», а не «2».
    @Test func missingJointKeepsFinger() {
        let three = SyntheticHands.hand(fingers: [true, true, true, false], thumb: .folded, chirality: .right,
                                        mirrored: true, depth: inZone)
        var lost = three
        lost[.ringDIP] = .missing
        var recognizer = GestureRecognizer()
        let steps = runFrames(&recognizer, count: 30) { $0.isMultiple(of: 2) ? [three] : [lost] }
        #expect(labels(steps) == ["3"])
        #expect(steps.allSatisfy { $0.candidate?.label == "3" })
    }

    /// Сработавшая поза, на кадр ставшая другой, не срабатывает второй раз после паузы, пока её держат.
    @Test func blipDoesNotRefire() {
        let three = SyntheticHands.counting(3, depth: inZone)
        let two = SyntheticHands.counting(1, depth: inZone)
        var recognizer = GestureRecognizer()
        let steps = runFrames(&recognizer, count: 75) { $0 == 15 ? [two] : [three] }
        #expect(labels(steps) == ["3"])
    }

    /// Рука, которую Vision видит через кадр, — не удержание: жест не срабатывает. Видна почти всегда — срабатывает.
    @Test func flickeringHandDoesNotHold() {
        let palm = SyntheticHands.palm(depth: inZone)
        var flickering = GestureRecognizer()
        #expect(labels(runFrames(&flickering, count: 30) { $0.isMultiple(of: 2) ? [palm] : [] }).isEmpty)
        var steady = GestureRecognizer()
        #expect(labels(runFrames(&steady, count: 30) { $0 % 6 == 5 ? [] : [palm] }) == ["5"])
    }

    /// Счёт пальцев в превью — всегда, даже вне зоны.
    @Test func fingerCountAlwaysShown() {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, [SyntheticHands.counting(3, depth: atBody), SyntheticHands.palm(depth: atBody)],
                        seconds: 0.2)
        #expect(steps.last?.fingerCount == 8)
    }
}
