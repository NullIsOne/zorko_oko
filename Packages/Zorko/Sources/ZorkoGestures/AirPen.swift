import CoreGraphics
import Foundation
import ZorkoCore

/// Почему перо поднято — для превью «Скелет».
public enum PenLift: Sendable, Hashable, Codable {
    /// Нет руки с одним указательным пальцем.
    case notPointing
    /// Указательный палец есть, но рука вне активной зоны (отвёл руку назад — перо поднято).
    case outOfZone(ZoneReason)
    /// Рука слишком мала в кадре или Vision в ней не уверен.
    case handTooSmall

    public var label: String {
        switch self {
        case .notPointing: "перо поднято: нет указательного пальца"
        case .outOfZone(let reason): "перо поднято: " + GestureBlock.outOfZone(reason).label
        case .handTooSmall: "перо поднято: рука мала"
        }
    }
}

/// Ластик — кулак в зоне: круг вокруг середины кулака радиусом по его размеру в кадре.
public struct PenEraser: Sendable, Equatable, Codable {
    /// Середина (доли кадра источника, начало слева сверху).
    public var center: CGPoint
    /// Радиус в долях высоты кадра.
    public var radius: Double
    /// Ширина кадра к высоте: радиус по x в долях ширины — `radius / aspect`.
    public var aspect: Double
    /// Где круг был на прошлом шаге, если ластик уже стирал: стирается вся полоса оттуда, а не только круг, —
    /// иначе при быстром кулаке между кадрами остаются полоски.
    public var from: CGPoint?

    public init(center: CGPoint, radius: Double, aspect: Double, from: CGPoint? = nil) {
        self.center = center
        self.radius = radius
        self.aspect = aspect
        self.from = from
    }

    /// Точка (доли кадра) внутри круга.
    public func contains(_ point: CGPoint) -> Bool {
        point.distance(to: center, aspect: aspect) <= radius
    }
}

/// Что делает перо в этом шаге.
public enum PenEvent: Sendable, Equatable, Codable {
    /// Перо опущено и стоит здесь (доли кадра источника, начало слева сверху): точка линии.
    case point(CGPoint)
    /// Перо поднялось: линия кончилась.
    case lift
    /// Кулак в зоне: стереть то, что внутри круга.
    case erase(PenEraser)
}

/// Перо рисования в воздухе по шагам `GestureRecognizer` (точки рук уже сглажены One Euro).
///
/// - Перо опущено, пока рука с одним разогнутым указательным пальцем в активной зоне; отвёл руку назад
///   (вышла из зоны) — перо поднято. Большой палец не важен: при письме Vision часто видит его отставленным.
///   Линия и курсор — у кончика указательного, как его видно в кадре и в «Скелете».
/// - Опускается перо, только когда указательный в зоне `armFrames` распознаваний: на записи разговора
///   22.12 рука на кадр-другой мелькала в зоне указательным и оставляла точки.
/// - Перо поднимается с задержкой `liftDelay`: палец ненадолго вышел из зоны, Vision потерял руку или палец —
///   перо ещё опущено, и вернувшийся рядом палец продолжает линию от последней точки (вернулся дальше
///   `rejoinDistance` — новая линия). Сразу поднимает перо только рука, явно отведённая к телу (указательный ближе
///   `pullBackAhead` к телу дольше `pullBackTime`), и ластик. По записи 15:28 перо за время рисования поднималось 5 раз.
/// - Пока рука в зоне и видна, перо не поднимается, даже если поза стала неопределённой или кончик на кадр-два
///   пропал: при письме кисть меняет угол, и «указательный» Vision видит не всегда. Линия идёт по оценке кончика,
///   если она рядом с последней точкой. Поднимают перо ясная другая поза (ладонь, ✌️, 👍, кулак) дольше
///   задержки, уход руки к телу, ластик и пропажа руки дольше задержки.
/// - Кулак в зоне — ластик: стирает то, где прошёл (круг радиусом `eraserScale` ладони). Включается после
///   `eraserArmFrames` распознаваний: на записи разговора кулак держался в зоне не дольше 3 кадров, при стирании
///   на записи 15:28 — 14. Стереть всё — «Хватит» или действие «Стереть всё».
public struct AirPen: Sendable {
    /// Состояние для превью и курсора.
    public struct State: Sendable, Equatable {
        /// Кончик указательного пальца (доли кадра), если рука с указательным есть, — где пойдёт линия.
        public var tip: CGPoint?
        public var isDown = false
        /// Почему перо поднято; nil — опущено.
        public var lift: PenLift? = .notPointing
        /// Ластик сейчас; nil — кулака в зоне нет.
        public var eraser: PenEraser?

        public init(tip: CGPoint? = nil, isDown: Bool = false, lift: PenLift? = .notPointing, eraser: PenEraser? = nil) {
            self.tip = tip
            self.isDown = isDown
            self.lift = lift
            self.eraser = eraser
        }
    }

    /// Пропуск позы короче этого не сбрасывает счёт до опускания пера и не выключает ластик, с.
    public static let dropoutGrace = 0.2
    /// Задержка подъёма пера по умолчанию, с.
    public static let defaultLiftDelay = 0.8
    /// Рука с неопределённой позой не дальше этого от последней точки (доли высоты кадра) — та же, что писала.
    public static let followDistance = 0.35
    /// Палец вернулся дальше этого от последней точки (доли высоты кадра) — новая линия, а не продолжение.
    public static let rejoinDistance = 0.2
    /// Указательный ближе этого к телу, м, дольше `pullBackTime` — руку явно отвели: перо поднимается без задержки.
    /// Один кадр не считается: на записи разговора глубина руки прыгала с 0,36 до 0,02 м и обратно за кадр.
    public static let pullBackAhead = 0.08
    public static let pullBackTime = 0.15
    /// Сколько распознаваний указательный должен быть в зоне, чтобы опустить перо;
    /// 15 Гц — 0,2 с. Пропуски короче `dropoutGrace` счёт не сбрасывают.
    public static let armFrames = 3
    /// Сколько распознаваний кулак должен быть в зоне, чтобы включить ластик; 15 Гц — около 0,3 с.
    public static let eraserArmFrames = 5
    /// Радиус ластика в длинах ладони: кулак примерно такой ширины.
    public static let eraserScale = 0.6

    public private(set) var state = State()

    /// Сколько перо ждёт пропавший или вышедший из зоны палец, прежде чем подняться, с.
    public var liftDelay: Double

    private var lastDown: Double?
    private var lastPoint: CGPoint?
    /// С какого момента указательный подряд у тела.
    private var pulledSince: Double?
    private var pen = Arming()
    private var fist = Arming()

    public init(liftDelay: Double = AirPen.defaultLiftDelay) {
        self.liftDelay = liftDelay
    }

    /// Шаг распознавателя → события пера.
    public mutating func process(_ step: GestureStep) -> [PenEvent] {
        let time = step.time
        var events: [PenEvent] = []
        let pointing = step.hands.filter { $0.shape.map(Self.isPointing) ?? false }
        let writer = pointing.first(where: \.counts) ?? pointing.first
        let tip = writer.flatMap(Self.tip)
        state.tip = tip
        let ready = writer?.counts == true && tip != nil
        pen.note(ready, time: time)
        let eraser = step.hands.first { $0.counts && $0.shape?.kind == .fist }.flatMap { hand -> PenEraser? in
            let size = hand.pose.palmSize(aspect: step.aspect)
            return size > 0 ? PenEraser(center: hand.pose.palmCenter, radius: size * Self.eraserScale, aspect: step.aspect) : nil
        }
        fist.note(eraser != nil, time: time)
        if Self.pulledBack(writer) {
            pulledSince = pulledSince ?? time
        } else if writer != nil {
            pulledSince = nil
        }
        let pulled = pulledSince.map { time - $0 >= Self.pullBackTime } ?? false
        if ready, let tip, lastDown != nil || pen.count >= Self.armFrames {
            if let last = lastPoint, lastDown.map({ time - $0 > Self.dropoutGrace }) == true,
               tip.distance(to: last, aspect: step.aspect) > Self.rejoinDistance {
                // Палец вернулся после пропуска, но далеко от линии: это уже новая линия.
                events.append(.lift)
            }
            lastDown = time
            lastPoint = tip
            state.isDown = true
            state.lift = nil
            events.append(.point(tip))
        } else if let last = lastDown, time - last <= liftDelay, !pulled, fist.count < Self.eraserArmFrames,
                  let follower = Self.follower(step.hands, near: lastPoint, aspect: step.aspect) {
            // Рука в зоне и видна, но поза неопределённая: перо держится, линия — по оценке кончика рядом.
            lastDown = time
            state.isDown = true
            state.lift = nil
            if let estimate = Self.tip(follower), let previous = lastPoint,
               estimate.distance(to: previous, aspect: step.aspect) <= Self.rejoinDistance {
                lastPoint = estimate
                state.tip = estimate
                events.append(.point(estimate))
            }
        } else if let last = lastDown, time - last <= liftDelay, !pulled, fist.count < Self.eraserArmFrames {
            // Палец ненадолго пропал или вышел из зоны: перо ещё опущено, точку не добавляем.
            state.isDown = true
            state.lift = nil
        } else {
            if lastDown != nil {
                events.append(.lift)
                lastDown = nil
                lastPoint = nil
            }
            state.isDown = false
            state.lift = writer.map(Self.lift) ?? .notPointing
        }
        if fist.count >= Self.eraserArmFrames, var eraser {
            eraser.from = state.eraser?.center
            state.eraser = eraser
            events.append(.erase(eraser))
        } else if eraser != nil || fist.count < Self.eraserArmFrames {
            state.eraser = nil
        }
        // Иначе пропуск кулака короче `dropoutGrace`: круг остаётся на месте, но не стирает.
        return events
    }

    /// Начать заново (рисование выключили).
    public mutating func reset() {
        self = AirPen(liftDelay: liftDelay)
    }

    /// Один указательный: разогнут указательный, средний, безымянный и мизинец согнуты; большой — любой.
    public static func isPointing(_ shape: HandShape) -> Bool {
        shape.extended.count == 5 && shape.extended[1] && !shape.extended[2...].contains(true)
    }
}

// MARK: - Private

private extension AirPen {
    /// Сколько распознаваний подряд поза в зоне; пропуски короче `dropoutGrace` не сбрасывают.
    struct Arming: Sendable {
        var count = 0
        var lastSeen: Double?

        mutating func note(_ seen: Bool, time: Double) {
            if seen {
                count = lastSeen.map { time - $0 <= AirPen.dropoutGrace } == true ? count + 1 : 1
                lastSeen = time
            } else if let last = lastSeen, time - last > AirPen.dropoutGrace {
                count = 0
            }
        }
    }

    static func tip(_ hand: HandReading) -> CGPoint? {
        let tip = hand.pose[.indexTip]
        if tip.isFound {
            return tip.cgPoint
        }
        let dip = hand.pose[.indexDIP]
        return dip.isFound ? dip.cgPoint : nil
    }

    /// Ясная поза — не перо: перо поднимается, если она держится дольше задержки.
    static func isClearOtherPose(_ shape: HandShape) -> Bool {
        [.openPalm, .victory, .thumbsUp, .fist].contains(shape.kind) && !isPointing(shape)
    }

    /// Рука в зоне с неопределённой позой у последней точки — та, что писала.
    static func follower(_ hands: [HandReading], near point: CGPoint?, aspect: Double) -> HandReading? {
        let candidates = hands.filter { hand in
            hand.zone.isInside && !hand.tooSmall && !(hand.shape.map(isClearOtherPose) ?? false)
        }
        guard let point else {
            return candidates.first
        }
        let distance = { (hand: HandReading) in hand.pose.palmCenter.distance(to: point, aspect: aspect) }
        return candidates.filter { distance($0) <= followDistance }.min { distance($0) < distance($1) }
    }

    /// Рука с указательным явно отведена к телу.
    static func pulledBack(_ hand: HandReading?) -> Bool {
        guard let hand, let ahead = hand.ahead else {
            return false
        }
        return ahead < pullBackAhead
    }

    static func lift(_ hand: HandReading) -> PenLift {
        if hand.tooSmall {
            return .handTooSmall
        }
        if case .outside(let reason) = hand.zone {
            return .outOfZone(reason)
        }
        return .notPointing
    }
}
