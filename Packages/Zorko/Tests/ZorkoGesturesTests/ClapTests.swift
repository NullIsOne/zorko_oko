import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Хлопок ладонями на синтетике: две ладони ребром к камере (ладонями друг к другу), 10 Гц, подставное время.
@Suite(.timeLimit(.minutes(1))) struct ClapTests {
    let aspect = 4.0 / 3
    let body = SyntheticHands.body(depth: 1.0)
    static let step = 0.1
    /// Ладони сходятся с 3 длин ладони до 0,4 за 0,3 с и расходятся.
    static let clap: [Double?] = [3, 3, 3, 2.2, 1.0, 0.4, 1.2, 2.0, 2.5, nil]

    /// Две ладони, между серединами `gap` длин ладони.
    func pair(_ gap: Double, center: CGPoint = CGPoint(x: 0.5, y: 0.6), size: Double = 0.15) -> [HandPose] {
        [(-1.0, HandPose.Chirality.right), (1.0, .left)].map { sign, chirality in
            SyntheticHands.hand(fingers: [true, true, true, true], thumb: .folded,
                                wrist: CGPoint(x: center.x + sign * gap * size / 2 / aspect, y: center.y + 0.725 * size),
                                size: size, aspect: aspect, chirality: chirality, mirrored: sign > 0, depth: 0.7, side: 0.15)
        }
    }

    struct Result {
        var labels: [String] = []
        var rejections: [GestureBlock] = []
        var steps: [GestureStep] = []
    }

    /// Прогон: `gaps` по шагам (nil — рук нет), с `start`; `sound` nil — микрофон не работает.
    func run(_ recognizer: inout GestureRecognizer, _ gaps: [Double?], start: Double = 0, sound: SoundCue? = nil) -> Result {
        var result = Result()
        for (index, gap) in gaps.enumerated() {
            let observation = HandsObservation(time: start + Double(index) * Self.step, hands: gap.map { pair($0) } ?? [],
                                               body: body, aspect: aspect, sound: sound)
            let step = recognizer.process(observation)
            result.labels += step.events.map(\.candidate.label)
            result.rejections += step.rejections.filter { $0.candidate.gesture == .clap }.map(\.reason)
            result.steps.append(step)
        }
        return result
    }

    /// Без микрофона: быстрое сближение и расхождение — 👏 посередине между ладонями, бургер на подходе
    /// не срабатывает (зазор быстро меняется).
    @Test func clapWithoutMicrophone() throws {
        var recognizer = GestureRecognizer()
        let result = run(&recognizer, Self.clap)
        #expect(result.labels == ["👏"])
        let event = try #require(result.steps.flatMap(\.events).first)
        #expect(abs(event.candidate.position.x - 0.5) < 0.02 && abs(event.candidate.position.y - 0.6) < 0.03)
        #expect(event.candidate.size.map { abs($0 - 0.15) < 0.02 } == true)
    }

    /// С микрофоном: пик звука у касания — хлопок; пика нет — отказ «нет звука хлопка», он виден в превью.
    @Test func clapWithMicrophone() {
        var heard = GestureRecognizer()
        #expect(run(&heard, Self.clap, sound: SoundCue(onsets: [0.48])).labels == ["👏"])
        var late = GestureRecognizer()
        let silent = run(&late, Self.clap + [2.5, 2.5], sound: SoundCue(onsets: [0.9]))
        #expect(silent.labels.isEmpty)
        #expect(silent.rejections == [.noClapSound])
        #expect(silent.steps.last?.clapBlock == .noClapSound)
    }

    /// С микрофоном пороги мягче: сближение с 2,1 длины ладони засчитывается со звуком, без звука — «сошлись
    /// медленно» (без микрофона нужно сойтись с большего расстояния).
    @Test func microphoneSoftensMotion() {
        let gentle: [Double?] = [2.1, 2.1, 2.1, 1.4, 0.3, 1.2, 1.9, 2.3, nil]
        var withSound = GestureRecognizer()
        #expect(run(&withSound, gentle, sound: SoundCue(onsets: [0.4])).labels == ["👏"])
        var without = GestureRecognizer()
        let strict = run(&without, gentle)
        #expect(strict.labels.isEmpty)
        #expect(strict.rejections == [.slowClap])
    }

    /// Медленное сближение — не хлопок, причина «сошлись медленно».
    @Test func slowConvergenceIsNotClap() {
        var recognizer = GestureRecognizer()
        let slow: [Double?] = [3, 2.8, 2.6, 2.4, 2.2, 2.0, 1.8, 1.6, 1.4, 1.2, 1.0, 0.8, 0.6, 1.0, 1.5, 2.0, nil]
        let result = run(&recognizer, slow)
        #expect(!result.labels.contains("👏"))
        #expect(result.rejections == [.slowClap])
    }

    /// Ладони сошлись и остались вместе — не хлопок, причина «ладони не разошлись».
    @Test func foldedHandsAreNotClap() {
        var recognizer = GestureRecognizer()
        let result = run(&recognizer, [3, 3, 3, 2.2, 1.0, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, nil])
        #expect(!result.labels.contains("👏"))
        #expect(result.rejections == [.notApart])
    }

    /// Сложенные ладони Vision видит одной рукой: рука пропала сразу после быстрого сближения — касание.
    @Test func mergedHandsCountAsTouch() {
        var recognizer = GestureRecognizer()
        #expect(run(&recognizer, [3, 3, 3, 2.2, 1.0, nil, 1.2, 2.0, 2.5, nil]).labels == ["👏"])
    }

    /// Пауза 1,5 с: второй хлопок через 1 с не срабатывает, через 2 с — срабатывает.
    @Test func cooldown() {
        var recognizer = GestureRecognizer()
        var labels = run(&recognizer, Self.clap).labels
        labels += run(&recognizer, Self.clap, start: 1).labels
        #expect(labels == ["👏"])
        labels += run(&recognizer, Self.clap, start: 3).labels
        #expect(labels == ["👏", "👏"])
    }

    /// Смазанный хлопок (запись 16:17): ладони разведены, на кадре у пика звука рук нет, потом ладони вместе и не
    /// расходятся. С пиком — 👏 сразу на кадре пика; без пика и без микрофона — не хлопок (ладони не разошлись).
    @Test func blurredClapIsHeard() {
        let blurred: [Double?] = [4, 4, 4, nil, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, nil]
        var heard = GestureRecognizer()
        let result = run(&heard, blurred, sound: SoundCue(onsets: [0.3]))
        #expect(result.labels == ["👏"])
        #expect(result.steps[3].events.map(\.candidate.label) == ["👏"])
        #expect(result.rejections.isEmpty)
        var silent = GestureRecognizer()
        #expect(run(&silent, blurred, sound: SoundCue(onsets: [])).labels.isEmpty)
        var noMicrophone = GestureRecognizer()
        #expect(run(&noMicrophone, blurred).labels.isEmpty)
    }

    /// Ладони нашлись вместе сразу после пика (на кадре касания их не было): хлопок, место — между ладонями.
    @Test func togetherAfterOnsetIsHeard() throws {
        var recognizer = GestureRecognizer()
        let result = run(&recognizer, [nil, 3.5, 3.5, nil, 0.6, 0.6, 0.6, 0.6, 0.6, 0.6, nil], sound: SoundCue(onsets: [0.38]))
        #expect(result.labels == ["👏"])
        let event = try #require(result.steps.flatMap(\.events).first)
        #expect(abs(event.candidate.position.x - 0.5) < 0.03)
    }

    /// Сложенные ладони и стук рядом — не хлопок.
    @Test func foldedHandsWithKnockAreNotClap() {
        var recognizer = GestureRecognizer()
        let folded = run(&recognizer, [3, 3, 3, 2.2, 1.0, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, nil],
                         sound: SoundCue(onsets: [1.0]))
        #expect(!folded.labels.contains("👏"))
    }

    /// Пока руки идут к хлопку и после него — свайпа нет: ладонь, прошедшая кадр через 0,9 с после хлопка
    /// (рук уже нет), не свайп; через 1,7 с после хлопка — свайп.
    @Test func clapGivesNoSwipe() {
        var recognizer = GestureRecognizer()
        var labels = run(&recognizer, Self.clap).labels
        #expect(labels == ["👏"])
        for start in [1.5, 2.3] {
            for index in 0 ... 8 {
                let x = 0.7 - min(Double(index) / 6, 1) * 0.4
                let step = recognizer.process(HandsObservation(time: start + Double(index) * 0.05,
                                                               hands: [SyntheticHands.palm(wrist: CGPoint(x: x, y: 0.75), depth: 0.7)],
                                                               body: body, aspect: aspect))
                labels += step.events.map(\.candidate.label)
            }
        }
        #expect(labels == ["👏", "➡️"])
    }

    /// Две раскрытые ладони разводятся в стороны (между хлопками на записи 16:17) — не свайп.
    @Test func spreadingHandsAreNotSwipe() {
        var recognizer = GestureRecognizer()
        var labels: [String] = []
        for index in 0 ... 10 {
            let spread = min(Double(index) / 5, 1) * 0.3
            let hands = [0.45 - spread, 0.55 + spread].map { SyntheticHands.palm(wrist: CGPoint(x: $0, y: 0.75), depth: 0.7) }
            let step = recognizer.process(HandsObservation(time: Double(index) * 0.06, hands: hands, body: body, aspect: aspect))
            labels += step.events.map(\.candidate.label)
        }
        #expect(!labels.contains("➡️") && !labels.contains("⬅️"))
    }

    /// Сердечко, бургер и пик звука без рук — не хлопок; выключенный хлопок не срабатывает.
    @Test func otherGesturesAreNotClap() {
        var heart = GestureRecognizer()
        var labels: [String] = []
        for index in 0 ..< 20 {
            let step = heart.process(HandsObservation(time: Double(index) * Self.step, hands: SyntheticHands.heart(depth: 0.7),
                                                      body: body, aspect: aspect, sound: SoundCue(onsets: [0.5])))
            labels += step.events.map(\.candidate.label)
        }
        #expect(labels == ["🫶"])
        var burger = GestureRecognizer()
        let forming: [Double?] = [2.6, 2.4, 2.2, 2.0, 1.8, 1.6, 1.6, 1.6, 1.6, 1.6, 1.6, 1.6, 1.6, nil]
        let held = run(&burger, forming, sound: SoundCue(onsets: [0.6]))
        #expect(held.labels == ["🍔"])
        #expect(held.rejections.isEmpty)
        var empty = GestureRecognizer()
        #expect(run(&empty, [nil, nil, nil, nil, nil], sound: SoundCue(onsets: [0.1, 0.2, 0.3])).labels.isEmpty)
        var configuration = GestureConfiguration()
        configuration.enabled.remove(.clap)
        var disabled = GestureRecognizer(configuration: configuration)
        #expect(!run(&disabled, Self.clap).labels.contains("👏"))
    }
}
