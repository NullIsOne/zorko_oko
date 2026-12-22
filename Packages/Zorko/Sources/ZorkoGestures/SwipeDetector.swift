import CoreGraphics
import Foundation
import ZorkoCore

/// Свайп раскрытой ладонью в активной зоне: ладонь проходит не меньше `minimumDistance` ширины кадра
/// за `durationRange` почти горизонтально. Направление — как его видит пользователь: кадр камеры
/// не зеркальный, и рука, ушедшая вправо от пользователя, в кадре уходит влево.
///
/// Смягчения по проверке владельца 22.12 (на записи 15:28 и прочих ложных свайпов нет даже с вдвое мягкими
/// порогами):
/// - на быстром свайпе Vision теряет руку на кадр, и ладонь появляется на 0,45 высоты кадра дальше (около
///   2 высот кадра в секунду) — путь не обрывается, пока скачок меньше `maximumJump` и не быстрее `maximumSpeed`;
///   при двух ладонях путь ведёт ближайшая, а переход на другую ладонь (скачок за кадр) путь обрывает;
/// - быстрая ладонь (не медленнее `fastSpeed`) засчитывается с пути `fastDistance`;
/// - ладонь, ушедшая за левый или правый край кадра в конце движения, засчитывается с пути `edgeDistance`.
public struct SwipeDetector: Sendable {
    /// Сколько ширины кадра должна пройти ладонь.
    public static let minimumDistance = 0.25
    /// Сколько, если ладонь идёт не медленнее `fastSpeed` ширины кадра в секунду.
    public static let fastDistance = 0.18
    public static let fastSpeed = 1.2
    /// Сколько, если в конце ладонь пропала у края кадра (не дальше `edgeMargin` от него).
    public static let edgeDistance = 0.15
    public static let edgeMargin = 0.12
    /// За сколько секунд.
    public static let durationRange: ClosedRange<Double> = 0.15 ... 0.6
    /// Вертикаль не больше этой доли горизонтали (в одной мере): иначе это не свайп, а взмах.
    public static let maximumSlope = 0.5
    /// Пропуск ладони короче этого путь не обрывает, с.
    public static let dropoutGrace = 0.2
    /// Скачок ладони между распознаваниями больше этого (доли высоты кадра) или быстрее `maximumSpeed`
    /// (высот кадра в секунду) — другая рука, путь заново.
    public static let maximumJump = 0.8
    public static let maximumSpeed = 3.0

    /// Путь ладони: время и место (доли кадра).
    private var track: [(time: Double, point: CGPoint)] = []
    /// Уход за край уже проверен для этого пропуска ладони.
    private var exitChecked = false

    public init() {}

    /// Шаг распознавания → свайп; `aspect` — ширина кадра к высоте (вертикаль и горизонталь в одной мере).
    /// `hands` — руки этого шага: путь ведёт раскрытая ладонь в зоне.
    public mutating func process(_ hands: [HandReading], time: Double, aspect: Double) -> GestureCandidate? {
        let palms = hands.filter { $0.counts && $0.shape.map(Self.isOpen) == true }.map(\.pose.palmCenter)
        let point = track.last.map { last in
            palms.min { $0.distance(to: last.point, aspect: aspect) < $1.distance(to: last.point, aspect: aspect) }
        } ?? palms.first
        guard let point else {
            return palmMissing(time: time, aspect: aspect)
        }
        exitChecked = false
        if let last = track.last {
            let jump = point.distance(to: last.point, aspect: aspect)
            if jump > Self.maximumJump || jump > Self.maximumSpeed * (time - last.time) {
                track = []
            }
        }
        track.append((time, point))
        track.removeAll { time - $0.time > Self.durationRange.upperBound }
        guard let swipe = detect(aspect: aspect) else {
            return nil
        }
        track = []
        return swipe
    }

    /// Путь начать заново (например, после смены настроек).
    public mutating func reset() {
        track = []
        exitChecked = false
    }

    /// Раскрытая ладонь: четыре пальца разогнуты (большой любой).
    public static func isOpen(_ shape: HandShape) -> Bool {
        shape.extended.count == 5 && !shape.extended[1...].contains(false)
    }
}

// MARK: - Private

private extension SwipeDetector {
    /// Ладони нет: ушла за край в конце движения — свайп (проверяется один раз за пропуск); долгий пропуск
    /// обрывает путь.
    mutating func palmMissing(time: Double, aspect: Double) -> GestureCandidate? {
        if !exitChecked {
            exitChecked = true
            if let swipe = edgeExit(aspect: aspect) {
                track = []
                return swipe
            }
        }
        if let last = track.last, time - last.time > Self.dropoutGrace {
            track = []
        }
        return nil
    }

    /// Есть ли в пути точка, от которой до последней ладонь прошла свайп.
    func detect(aspect: Double) -> GestureCandidate? {
        guard let end = track.last else {
            return nil
        }
        for start in track.dropLast() {
            let elapsed = end.time - start.time, dx = end.point.x - start.point.x
            let needed = abs(dx) >= Self.fastSpeed * elapsed ? Self.fastDistance : Self.minimumDistance
            if Self.durationRange.contains(elapsed), abs(dx) >= needed, isLevel(from: start.point, to: end.point, aspect) {
                return Self.swipe(dx: dx, at: end.point)
            }
        }
        return nil
    }

    /// Ладонь пропала у края кадра, а перед этим шла к нему.
    func edgeExit(aspect: Double) -> GestureCandidate? {
        guard let end = track.last else {
            return nil
        }
        let side: Double
        if end.point.x <= Self.edgeMargin {
            side = -1
        } else if end.point.x >= 1 - Self.edgeMargin {
            side = 1
        } else {
            return nil
        }
        for start in track.dropLast() {
            let elapsed = end.time - start.time, dx = end.point.x - start.point.x
            if elapsed <= Self.durationRange.upperBound, dx * side >= Self.edgeDistance,
               isLevel(from: start.point, to: end.point, aspect) {
                return Self.swipe(dx: dx, at: end.point)
            }
        }
        return nil
    }

    func isLevel(from start: CGPoint, to end: CGPoint, _ aspect: Double) -> Bool {
        abs(end.y - start.y) <= abs(end.x - start.x) * aspect * Self.maximumSlope
    }

    /// В кадре влево — у пользователя вправо.
    static func swipe(dx: Double, at point: CGPoint) -> GestureCandidate {
        GestureCandidate(gesture: dx < 0 ? .swipeRight : .swipeLeft, position: point)
    }
}
