import CoreGraphics
import Foundation
import ZorkoCore

/// Пороги распознавателя; время удержания настраивается в окне («чувствительность»).
public struct GestureConfiguration: Sendable, Equatable, Codable {
    /// Удержание по умолчанию, с: на записях 22.12 с 0,4 с ложных на разговоре на одно меньше, чем с 0,3,
    /// а жесты срабатывают те же.
    public static let defaultHoldTime = 0.4

    /// Сколько поза должна продержаться в зоне, с.
    public var holdTime: Double
    /// Пауза после срабатывания для того же жеста, с.
    public var cooldown: Double
    /// Включённые жесты. Выключенный именованный жест не мешает счёту: выключил ✌️ — два пальца показывают «2».
    public var enabled: Set<Gesture>
    /// Ладонь меньше этой доли высоты кадра — рука слишком далеко, жест не считается.
    public var minimumPalm: Double
    /// Уверенность Vision в руке меньше этого — рука не считается.
    public var minimumConfidence: Double

    public init(holdTime: Double = Self.defaultHoldTime, cooldown: Double = 2, enabled: Set<Gesture> = Set(Gesture.allCases),
                minimumPalm: Double = 0.05, minimumConfidence: Double = 0.5) {
        self.holdTime = holdTime
        self.cooldown = cooldown
        self.enabled = enabled
        self.minimumPalm = minimumPalm
        self.minimumConfidence = minimumConfidence
    }

    enum CodingKeys: String, CodingKey {
        case holdTime, cooldown, enabled, minimumPalm, minimumConfidence
    }

    /// Незнакомые жесты в `enabled` (из записей и настроек других версий) пропускаются.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = GestureConfiguration()
        holdTime = try container.decodeIfPresent(Double.self, forKey: .holdTime) ?? defaults.holdTime
        cooldown = try container.decodeIfPresent(Double.self, forKey: .cooldown) ?? defaults.cooldown
        let enabled = try container.decodeIfPresent([String].self, forKey: .enabled)
        self.enabled = enabled.map { Set($0.compactMap(Gesture.init(rawValue:))) } ?? defaults.enabled
        minimumPalm = try container.decodeIfPresent(Double.self, forKey: .minimumPalm) ?? defaults.minimumPalm
        minimumConfidence = try container.decodeIfPresent(Double.self, forKey: .minimumConfidence) ?? defaults.minimumConfidence
    }
}

/// Рука после сглаживания с решениями по ней — для превью «Скелет» и записи.
public struct HandReading: Sendable, Equatable {
    public var pose: HandPose
    /// nil — не хватает точек.
    public var shape: HandShape?
    public var zone: ZoneVerdict
    /// Рука слишком мала или Vision в ней не уверен.
    public var tooSmall: Bool
    /// Насколько ладонь ближе тела, м; nil — нет глубины.
    public var ahead: Double?

    /// Рука годится для жеста: форма есть, в зоне и не мала.
    public var counts: Bool { shape != nil && zone.isInside && !tooSmall }
}

/// Результат одного распознавания.
public struct GestureStep: Sendable, Equatable {
    public var time: Double
    /// Ширина кадра к высоте.
    public var aspect = 4.0 / 3
    public var hands: [HandReading] = []
    /// Тело, по которому решала зона (может быть запомненным, если в этом кадре плеч не нашли).
    public var body: BodyAnchors?
    /// Рамка зоны для превью.
    public var zoneRegion: CGRect?
    /// Поза без учёта зоны и размера руки — что показал бы человек, будь рука в зоне.
    public var pose: GestureCandidate?
    /// Поза, которая считается: руки в зоне.
    public var candidate: GestureCandidate?
    /// Доля удержания 0…1.
    public var holdProgress: Double = 0
    /// Почему поза сейчас не срабатывает; nil — поза сработала или позы нет.
    public var block: GestureBlock?
    /// Сработавший жест, который всё ещё держат.
    public var held: GestureCandidate?
    public var events: [GestureEvent] = []
    /// Позы, отсечённые к этому кадру (поза кончилась, а жест не сработал).
    public var rejections: [GestureRejection] = []

    /// Разогнутых пальцев на руках, которые считаются (если ни одна не в зоне — на всех видимых): в превью видно,
    /// правильно ли распознаётся каждый палец. Опущенная вторая рука вне зоны сюда не попадает.
    public var fingerCount: Int { GestureRecognizer.shown(hands).compactMap(\.shape?.count).reduce(0, +) }
}

/// Распознаватель жестов: сглаживание точек, форма каждой руки, активная зона, удержание, пауза после
/// срабатывания. Чистый Swift без Vision: один и тот же код работает вживую и в офлайн-прогоне по записи.
///
/// - Поза должна продержаться `holdTime` в зоне; короткие пропуски распознавания (до `dropoutGrace`) удержание
///   не сбрасывают.
/// - Сработавший жест не повторяется, пока позу держат; тот же жест снова — только после паузы `cooldown`.
/// - Одна рука: именованный жест, если он включён (👍, ✌️), иначе счёт пальцев (открытая ладонь — «5»);
///   одни большие пальцы — не счёт (это недодержанный 👍), рука ребром к камере — тоже.
///   Две руки: сердечко, затем одинаковые 👍 или ✌️ на обеих, иначе сумма пальцев.
public struct GestureRecognizer: Sendable {
    /// Пропуск позы короче этого не прерывает удержание, с.
    public static let dropoutGrace = 0.2
    /// Поза должна быть хотя бы в такой доле кадров удержания.
    public static let minimumSeenShare = 0.75
    /// Тело без плеч в кадре помним столько, с: Vision теряет плечи, когда руки подняты (запись 22.12: счёт
    /// двумя руками шёл 7 с без тела), а сидящий человек почти не двигается.
    public static let bodyMemory = 10.0
    /// Глубина тела — 75-й процентиль замеров за это время, с.
    public static let bodyDepthWindow = 1.5
    /// Замер тела ближе прежнего больше чем на столько, м, при руке впереди тела на `forwardHand` — это рука
    /// закрыла торс (записи 22.12: 0,82 → 0,55 м, а с ним и рука «не впереди»); такой замер не берём.
    public static let occlusionTolerance = 0.05
    public static let forwardHand = 0.1
    /// Поза короче этого вне зоны — мелькание, в отказы не пишется, с.
    public static let minimumRejectionDuration = 0.15
    /// Рука ближе этого (доли кадра) к прошлой — та же рука (для гистерезиса зоны).
    static let sameHandDistance = 0.25
    /// Поза срабатывает, только если за удержание сдвинулась не больше чем на столько (доли высоты кадра):
    /// ладонь на свайпе проходит четверть кадра и не должна давать «5». На записях 22.12 сердечко двумя руками
    /// уходит до 0,08–0,12, медленный свайп за 0,4 с — на 0,2 и больше.
    public static let maximumHoldDrift = 0.15
    /// Пауза после свайпа в любую сторону, с: обратный ход руки после свайпа — не свайп назад.
    public static let swipeCooldown = 1.0

    public var configuration: GestureConfiguration
    public let zone: any ActiveZone

    private var smoother = HandSmoother()
    private var previousHands: [(palm: CGPoint, inside: Bool, shape: HandShape?)] = []
    private var rememberedBody: (body: BodyAnchors, time: Double)?
    private var bodyDepths: [(depth: Double, time: Double)] = []
    private var hold: Hold?
    private var swipe = SwipeDetector()
    private var lastSwipe: Double?
    private var episode: Episode?
    /// Когда жест (с числом пальцев) срабатывал в последний раз.
    private var lastFired: [String: Double] = [:]

    public init(configuration: GestureConfiguration = GestureConfiguration(), zone: any ActiveZone = DepthActiveZone()) {
        self.configuration = configuration
        self.zone = zone
    }

    /// Руки для позы и пальцев в превью: те, что в зоне, а если таких нет — все. Иначе опущенная вторая рука
    /// (кулак у тела, большой палец Vision видит отставленным) прибавляет к позе единицу (запись 22.12 12:49:
    /// «поза 3» при показанной двойке).
    public static func shown(_ hands: [HandReading]) -> [HandReading] {
        hands.contains(where: \.counts) ? hands.filter(\.counts) : hands
    }

    public mutating func process(_ observation: HandsObservation) -> GestureStep {
        let time = observation.time
        var step = GestureStep(time: time)
        step.aspect = observation.aspect
        let body = body(for: observation)
        step.body = body
        step.zoneRegion = zone.region(body: body, aspect: observation.aspect)
        step.hands = read(smoother.smooth(observation.hands, time: time), body: body, aspect: observation.aspect)
        previousHands = step.hands.map { ($0.pose.palmCenter, $0.counts, $0.shape) }
        step.pose = Self.candidate(Self.shown(step.hands).filter { $0.shape != nil }, configuration: configuration,
                                   aspect: observation.aspect)
        step.candidate = Self.candidate(step.hands.filter(\.counts), configuration: configuration, aspect: observation.aspect)
        if step.candidate == nil, step.pose != nil {
            step.block = Self.outsideBlock(step.hands)
        }
        updateHold(&step, aspect: observation.aspect)
        updateSwipe(&step, aspect: observation.aspect)
        updateEpisode(&step)
        return step
    }
}

// MARK: - Private

private extension GestureRecognizer {
    struct Hold: Sendable {
        var candidate: GestureCandidate
        var start: Double
        var lastSeen: Double
        var fired = false
        /// Где поза была в начале удержания и насколько от него отходила (доли высоты кадра).
        var origin: CGPoint
        var drift = 0.0
        /// Кадров с начала удержания и в скольких из них поза была.
        var frames = 1
        var seen = 1
        /// Другая поза, появившаяся во время удержания, и с какого момента.
        var pending: (candidate: GestureCandidate, start: Double)?
    }

    /// Поза без учёта зоны: от появления до конца — для учёта «почти сработавших».
    struct Episode: Sendable {
        var candidate: GestureCandidate
        var start: Double
        var lastSeen: Double
        var fired = false
        var block: GestureBlock?
    }

    static func key(_ candidate: GestureCandidate) -> String {
        "\(candidate.gesture.rawValue)\(candidate.count.map { "-\($0)" } ?? "")"
    }

    mutating func body(for observation: HandsObservation) -> BodyAnchors? {
        let time = observation.time
        if var body = observation.body, let depth = body.depth, !occluded(depth, hands: observation.hands) {
            bodyDepths.append((depth, time))
            bodyDepths.removeAll { time - $0.time > Self.bodyDepthWindow }
            let sorted = bodyDepths.map(\.depth).sorted()
            body.depth = sorted[min(Int(Double(sorted.count) * 0.75), sorted.count - 1)]
            rememberedBody = (body, time)
            return body
        }
        guard let remembered = rememberedBody, time - remembered.time <= Self.bodyMemory else {
            return observation.body
        }
        // Плечи видны, а глубины нет или её закрыла рука — место берём новое, глубину прежнюю.
        guard var body = observation.body, body.center != nil else {
            return remembered.body
        }
        body.depth = remembered.body.depth
        rememberedBody = (body, time)
        return body
    }

    func occluded(_ depth: Double, hands: [HandPose]) -> Bool {
        guard let stable = rememberedBody?.body.depth, depth < stable - Self.occlusionTolerance else {
            return false
        }
        return hands.contains { hand in
            hand.depth.map { $0 <= stable - Self.forwardHand } ?? false
        }
    }

    func read(_ hands: [HandPose], body: BodyAnchors?, aspect: Double) -> [HandReading] {
        let first = readEach(hands, body: body, aspect: aspect, companion: false)
        // Вторая рука при первой в зоне входит с меньшим выносом: при счёте двумя руками вторую выносят
        // меньше (запись 22.12: 13–20 см против 22–25 у первой).
        guard first.contains(where: \.counts) else {
            return first
        }
        return zip(first, readEach(hands, body: body, aspect: aspect, companion: true)).map { lone, paired in
            lone.counts ? lone : paired
        }
    }

    func readEach(_ hands: [HandPose], body: BodyAnchors?, aspect: Double, companion: Bool) -> [HandReading] {
        hands.map { pose in
            let palm = pose.palmCenter
            let wasInside = previousHands.contains { previous in
                previous.inside && previous.palm.distance(to: palm) <= Self.sameHandDistance
            }
            let previousShape = previousHands.min { lhs, rhs in
                lhs.palm.distance(to: palm) < rhs.palm.distance(to: palm)
            }.flatMap { previous in
                previous.palm.distance(to: palm) <= Self.sameHandDistance ? previous.shape : nil
            }
            let tooSmall = pose.palmSize(aspect: aspect) < configuration.minimumPalm
                || pose.confidence < configuration.minimumConfidence
            let ahead = both(body?.depth, pose.depth).map { $0 - $1 }
            return HandReading(pose: pose, shape: HandShape.classify(pose, aspect: aspect, previous: previousShape),
                               zone: zone.verdict(for: pose, body: body, aspect: aspect, wasInside: wasInside,
                                                  companion: companion),
                               tooSmall: tooSmall, ahead: ahead)
        }
    }

    static func outsideBlock(_ hands: [HandReading]) -> GestureBlock {
        let shaped = hands.filter { $0.shape != nil }
        if shaped.contains(where: \.tooSmall) {
            return .handTooSmall
        }
        for hand in shaped {
            if case .outside(let reason) = hand.zone {
                return .outOfZone(reason)
            }
        }
        return .notHeld
    }

    mutating func updateHold(_ step: inout GestureStep, aspect: Double) {
        let time = step.time
        if let candidate = step.candidate {
            if var current = hold, current.candidate.isSame(as: candidate) {
                current.lastSeen = time
                current.candidate.position = candidate.position
                current.drift = max(current.drift, candidate.position.distance(to: current.origin, aspect: aspect))
                current.frames += 1
                current.seen += 1
                current.pending = nil
                hold = current
            } else if var current = hold, time - current.lastSeen <= Self.dropoutGrace {
                // Другая поза на кадр-другой — мигание распознавания, как пропуск: удержание (и сработавший
                // жест) не сбрасывается. Иначе после паузы тот же жест срабатывает второй раз (запись 22.12:
                // тройка, на кадр ставшая двойкой). Держится дольше — удержание новой позы с её начала.
                let start = current.pending.flatMap { $0.candidate.isSame(as: candidate) ? $0.start : nil } ?? time
                current.pending = (candidate, start)
                current.frames += 1
                hold = current
            } else {
                let start = hold?.pending.flatMap { $0.candidate.isSame(as: candidate) ? $0.start : nil } ?? time
                hold = Hold(candidate: candidate, start: start, lastSeen: time, origin: candidate.position)
            }
        } else if let current = hold, time - current.lastSeen > Self.dropoutGrace {
            hold = nil
        } else {
            hold?.frames += 1
        }
        guard var current = hold else {
            return
        }
        step.holdProgress = configuration.holdTime > 0 ? min((time - current.start) / configuration.holdTime, 1) : 1
        if current.fired {
            step.held = current.candidate
            step.block = nil
            return
        }
        // Срабатывает только поза, которая есть в этом кадре, а не пропуск или мигание в конце удержания.
        guard step.candidate.map(current.candidate.isSame) == true else {
            return
        }
        // Поза, которую Vision видит через кадр, — не удержание (запись разговора 22.12: ладонь мелькнула
        // в зоне на 0,5 с в 4 кадрах из 6).
        guard time - current.start >= configuration.holdTime,
              Double(current.seen) >= Double(current.frames) * Self.minimumSeenShare
        else {
            step.block = current.drift > Self.maximumHoldDrift ? .moving : .notHeld
            return
        }
        guard current.drift <= Self.maximumHoldDrift else {
            step.block = .moving
            return
        }
        let key = Self.key(current.candidate)
        if let last = lastFired[key], time - last < configuration.cooldown {
            step.block = .cooldown
            return
        }
        current.fired = true
        hold = current
        lastFired[key] = time
        step.events.append(GestureEvent(candidate: current.candidate, time: time))
        step.held = current.candidate
        step.block = nil
    }

    /// Свайп раскрытой ладонью в зоне; сработавший свайп сбрасывает удержание «5».
    mutating func updateSwipe(_ step: inout GestureStep, aspect: Double) {
        guard let candidate = swipe.process(step.hands, time: step.time, aspect: aspect),
              configuration.enabled.contains(candidate.gesture) else {
            return
        }
        if let last = lastSwipe, step.time - last < Self.swipeCooldown {
            return
        }
        lastSwipe = step.time
        step.events.append(GestureEvent(candidate: candidate, time: step.time))
        hold = nil
        step.holdProgress = 0
        step.block = nil
    }

    mutating func updateEpisode(_ step: inout GestureStep) {
        let time = step.time
        if var current = episode, let pose = step.pose, current.candidate.isSame(as: pose) {
            current.lastSeen = time
            current.block = Self.stronger(current.block, step.block)
            current.fired = current.fired || step.events.contains { $0.candidate.isSame(as: pose) }
            episode = current
            return
        }
        if let current = episode, step.pose != nil || time - current.lastSeen > Self.dropoutGrace {
            close(current, into: &step)
            episode = nil
        }
        if let pose = step.pose, episode == nil {
            episode = Episode(candidate: pose, start: time, lastSeen: time,
                              fired: step.events.contains { $0.candidate.isSame(as: pose) }, block: step.block)
        }
    }

    func close(_ episode: Episode, into step: inout GestureStep) {
        let duration = episode.lastSeen - episode.start
        guard !episode.fired, let block = episode.block else {
            return
        }
        if case .outOfZone = block, duration < Self.minimumRejectionDuration {
            return
        }
        if block == .handTooSmall, duration < Self.minimumRejectionDuration {
            return
        }
        step.rejections.append(GestureRejection(candidate: episode.candidate, reason: block, duration: duration,
                                                time: step.time))
    }

    /// Какая причина отказа ближе к срабатыванию: пауза → не удержан → мала → вне зоны.
    static func stronger(_ lhs: GestureBlock?, _ rhs: GestureBlock?) -> GestureBlock? {
        func rank(_ block: GestureBlock?) -> Int {
            switch block {
            case .cooldown: 4
            case .notHeld, .moving: 3
            case .handTooSmall: 2
            case .outOfZone: 1
            case nil: 0
            }
        }
        return rank(rhs) > rank(lhs) ? rhs : lhs
    }

    static func candidate(_ hands: [HandReading], configuration: GestureConfiguration, aspect: Double) -> GestureCandidate? {
        let enabled = configuration.enabled
        let hands = Array(hands.sorted { $0.pose.palmSize(aspect: aspect) > $1.pose.palmSize(aspect: aspect) }.prefix(2))
        let shapes = hands.compactMap(\.shape)
        guard !shapes.isEmpty, shapes.count == hands.count else {
            return nil
        }
        let position = hands.count == 1 ? hands[0].pose.palmCenter : hands[0].pose.palmCenter.midpoint(with: hands[1].pose.palmCenter)
        if hands.count == 2, enabled.contains(.heart), let heart = heartPosition(hands[0].pose, hands[1].pose, aspect: aspect) {
            return GestureCandidate(gesture: .heart, position: heart)
        }
        let named = shapes.map { namedGesture($0.kind) }
        if let gesture = named[0], named.allSatisfy({ $0 == gesture }), enabled.contains(gesture) {
            let knucklesLeft = gesture == .thumbsUp ? knucklesLeft(hands[0].pose) : nil
            return GestureCandidate(gesture: gesture, position: position, knucklesLeft: knucklesLeft)
        }
        let count = shapes.map(\.count).reduce(0, +)
        // Одни большие пальцы — недодержанный 👍 (или 👍 и кулак), а не счёт.
        let thumbsOnly = shapes.allSatisfy { !$0.extended.dropFirst().contains(true) }
        // Рука ребром к камере: пальцы заслоняют друг друга, и Vision их не сосчитает (запись разговора 22.12:
        // ложное «2» на руке ребром, а у всех чисел на записях рука повёрнута к камере на 0,25 и больше).
        let edgeOn = hands.contains { hand in
            HandShape.palmFacing(hand.pose, aspect: aspect).map { abs($0) < edgeOnFacing } ?? false
        }
        guard enabled.contains(.count), count > 0, !thumbsOnly, !edgeOn else {
            return nil
        }
        return GestureCandidate(gesture: .count, count: count, position: position)
    }

    /// Основание среднего пальца левее запястья.
    static func knucklesLeft(_ hand: HandPose) -> Bool? {
        let wrist = hand[.wrist], knuckle = hand[.middleMCP]
        guard wrist.isFound, knuckle.isFound else {
            return nil
        }
        return knuckle.x < wrist.x
    }

    static func namedGesture(_ kind: HandShape.Kind) -> Gesture? {
        switch kind {
        case .thumbsUp: .thumbsUp
        case .victory: .victory
        case .openPalm, .fist, .pointing, .other: nil
        }
    }

    /// Сердечко: ладони рядом на одной высоте, кончики указательных сведены, большие (если Vision их нашёл)
    /// не дальше ладони друг от друга. Когда пальцы сложены сердечком, Vision часто не находит кончики больших
    /// и видит пальцы согнутыми (запись 22.12), поэтому форма рук не важна. Середина между ладонями; nil — нет.
    static func heartPosition(_ first: HandPose, _ second: HandPose, aspect: Double) -> CGPoint? {
        let indexes = (first[.indexTip], second[.indexTip]), thumbs = (first[.thumbTip], second[.thumbTip])
        let palm = (first.palmSize(aspect: aspect) + second.palmSize(aspect: aspect)) / 2
        guard palm > 0, indexes.0.isFound, indexes.1.isFound else {
            return nil
        }
        func distance(_ a: BodyPoint, _ b: BodyPoint) -> Double {
            a.cgPoint.distance(to: b.cgPoint, aspect: aspect)
        }
        let apart = abs(first.palmCenter.x - second.palmCenter.x) * aspect
        let level = abs(first.palmCenter.y - second.palmCenter.y)
        let thumbsClose = !thumbs.0.isFound || !thumbs.1.isFound || distance(thumbs.0, thumbs.1) <= palm * heartThumbs
        guard (palm * 0.5 ... palm * heartSpan).contains(apart), level <= palm, thumbsClose,
              distance(indexes.0, indexes.1) <= palm * heartTouch else {
            return nil
        }
        return first.palmCenter.midpoint(with: second.palmCenter)
    }

    /// Рука ребром к камере, если `HandShape.palmFacing` по модулю меньше этого.
    static var edgeOnFacing: Double { 0.15 }

    /// Кончики указательных «сведены», если между ними меньше этой доли ладони.
    static var heartTouch: Double { 0.45 }
    /// Большие пальцы не дальше этой доли ладони.
    static var heartThumbs: Double { 1.0 }
    /// Ладони не дальше этого (в ладонях) по горизонтали.
    static var heartSpan: Double { 2.2 }
}

private func both(_ lhs: Double?, _ rhs: Double?) -> (Double, Double)? {
    guard let lhs, let rhs else {
        return nil
    }
    return (lhs, rhs)
}
