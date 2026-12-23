import CoreGraphics
import Foundation
import ZorkoCore

/// Хлопок ладонями: две руки в зоне быстро сходятся до касания, потом расходятся. Расстояние между серединами
/// ладоней меряется в длинах ладони, чтобы не зависеть от того, как далеко человек от камеры.
///
/// - Касание — середины ладоней ближе `touchDistance`, или одна рука пропала у другой сразу после быстрого
///   сближения (сложенные ладони Vision часто видит одной рукой).
/// - До касания ладони были дальше на `approachDistance` и сходились не медленнее `minimumSpeed`.
/// - После касания ладони расходятся на `apartDistance` не позже `apartWindow` (сложенные ладони — не хлопок);
///   с пиком звука у касания расходиться не нужно.
/// - Микрофон работает — нужен резкий пик звука не дальше `soundWindow` от касания; звук приходит с задержкой,
///   его ждут до `soundWait`. Без микрофона пороги движения строже (`strictApproachDistance`, `strictSpeed`).
///
/// - С микрофоном хлопок засчитывается и по звуку, когда видео сближения не видит (запись 16:17: около 10 кадров
///   в секунду, ладони сходятся за кадр-два, на кадре касания Vision отдаёт руки без точек). Нужны резкий пик
///   звука и рядом с ним (`soundWindow` до, `touchAfter` после) касание: обе руки в зоне ближе `approachDistance`
///   или, после разведённых рук (`wideDistance`), руки пропали у самого пика. Перед пиком (`restWindow`) ладони
///   не были вместе, а за `leadWindow` до него хотя бы одна была от места касания дальше `approachDistance`.
///   Длина ладони — из последнего кадра, где она видна: на смазанных кадрах её нет. Решение — как только касание
///   нашлось: салют не опаздывает.
///
/// Сердечко и бургер — не хлопок: руки сходятся медленно и держатся, середины ладоней у сердечка не сходятся.
public struct ClapDetector: Sendable {
    /// Итог шага.
    public enum Outcome: Sendable, Equatable {
        case clap(GestureCandidate)
        /// Руки сошлись, но это не хлопок; `duration` — сколько шло сближение, с.
        case rejected(GestureCandidate, GestureBlock, duration: Double)
    }

    public static let touchDistance = 1.0
    public static let approachDistance = 1.2
    public static let strictApproachDistance = 1.8
    /// Длин ладони в секунду.
    public static let minimumSpeed = 4.0
    public static let strictSpeed = 7.0
    /// Сближение ищется не дальше стольких секунд до касания.
    public static let approachWindow = 1.0
    public static let apartDistance = 0.4
    public static let apartWindow = 0.5
    public static let soundWindow = 0.15
    public static let soundWait = 0.4
    /// Рука пропала не позже стольких секунд после быстрого сближения — касание.
    public static let mergeGap = 0.25
    /// Хлопок по звуку: касание ищется до стольких секунд после пика, сближение — за столько до него.
    public static let touchAfter = 0.35
    public static let leadWindow = 0.6
    /// Ладони вместе за столько до пика — они уже были сложены. Короче `leadWindow`: при частых хлопках (раз в
    /// секунду) руки ещё вместе после прошлого.
    public static let restWindow = 0.35
    /// Руки, разведённые хотя бы на столько длин ладони, пропали у пика — касание.
    public static let wideDistance = 2.0

    private var track: [Sample] = []
    private var touch: Touch?
    /// Кадры за последние `leadWindow + touchAfter` с — для хлопка по звуку.
    private var history: [Frame] = []
    private var palmSize: Double?
    /// Пики, по которым уже решили, и когда видео нашло последнее касание.
    private var decided: [Double] = []
    private var lastTouch: Double?

    public init() {}

    /// Шаг распознавания; `sound` nil — микрофон не работает.
    public mutating func process(_ hands: [HandReading], time: Double, aspect: Double, sound: SoundCue?) -> Outcome? {
        remember(hands, time: time, aspect: aspect)
        if var current = touch {
            return follow(&current, pair: Self.pair(hands, time: time, aspect: aspect), time: time, sound: sound)
        }
        if let outcome = watch(hands, time: time, aspect: aspect, sound: sound) {
            return outcome
        }
        if let sound, let outcome = heard(sound, time: time) {
            return outcome
        }
        return nil
    }

    public mutating func reset() {
        self = ClapDetector()
    }
}

// MARK: - Private

private extension ClapDetector {
    /// Две ладони: время, расстояние между серединами (длин ладони), середина между ними, длина ладони.
    struct Sample: Sendable {
        let time: Double
        let distance: Double
        let middle: CGPoint
        let size: Double
    }

    struct Touch: Sendable {
        let at: Sample
        let strict: Bool
        let approach: Double
        var apart = false
        var heard = false
    }

    /// Кадр для хлопка по звуку: середины ладоней в зоне (точки есть, длины ладони может не быть) и сколько рук с точками.
    struct Frame: Sendable {
        let time: Double
        let palms: [CGPoint]
        let posed: Int
        let size: Double?
        let aspect: Double

        /// Расстояние между двумя ладонями в длинах ладони.
        var distance: Double? {
            guard palms.count >= 2, let size, size > 0 else {
                return nil
            }
            return palms[0].distance(to: palms[1], aspect: aspect) / size
        }

        var middle: CGPoint? {
            palms.count >= 2 ? palms[0].midpoint(with: palms[1]) : nil
        }
    }

    mutating func remember(_ hands: [HandReading], time: Double, aspect: Double) {
        let inZone = hands.filter { $0.zone.isInside && $0.pose.hasPalm }
        let sizes = inZone.map { $0.pose.palmSize(aspect: aspect) }.filter { $0 > 0 }
        if !sizes.isEmpty {
            palmSize = sizes.reduce(0, +) / Double(sizes.count)
        }
        history.append(Frame(time: time, palms: inZone.map(\.pose.palmCenter), posed: hands.filter(\.pose.hasPalm).count,
                             size: palmSize, aspect: aspect))
        history.removeAll { time - $0.time > Self.leadWindow + Self.touchAfter + Self.soundWait }
        decided.removeAll { time - $0 > Self.leadWindow + Self.touchAfter + Self.soundWait }
    }

    /// Хлопок по видео: сближение двух ладоней до касания.
    mutating func watch(_ hands: [HandReading], time: Double, aspect: Double, sound: SoundCue?) -> Outcome? {
        let pair = Self.pair(hands, time: time, aspect: aspect)
        if let pair {
            track.append(pair)
            track.removeAll { time - $0.time > Self.approachWindow }
            if pair.distance <= Self.touchDistance {
                return touched(at: pair, sound: sound)
            }
            return nil
        }
        // Одна рука пропала у другой сразу после быстрого сближения — касание там, куда шли ладони.
        if let last = track.last, time - last.time <= Self.mergeGap, last.distance <= Self.touchDistance * 2,
           hands.filter(Self.usable).count < 2, closingSpeed() >= Self.minimumSpeed {
            let merged = Sample(time: time, distance: Self.touchDistance / 2, middle: last.middle, size: last.size)
            return touched(at: merged, sound: sound)
        }
        if let last = track.last, time - last.time > Self.mergeGap {
            track = []
        }
        return nil
    }

    /// Хлопок по звуку: пик ещё не разобран и видео его не засчитало. Касание нашлось — хлопок; прошло
    /// `touchAfter` без касания — пик не от хлопка.
    mutating func heard(_ sound: SoundCue, time: Double) -> Outcome? {
        for onset in sound.onsets.sorted() where time >= onset && !decided.contains(onset) {
            guard time - onset <= Self.touchAfter + Self.soundWait,
                  lastTouch.map({ abs(onset - $0) > Self.soundWait }) ?? true else {
                decided.append(onset)
                continue
            }
            if let candidate = touch(around: onset) {
                decided.append(onset)
                track = []
                return .clap(candidate)
            }
            if time - onset > Self.touchAfter {
                decided.append(onset)
            }
        }
        return nil
    }

    /// Касание у пика: ладони сошлись рядом с ним или пропали у самого пика после разведённых рук.
    func touch(around onset: Double) -> GestureCandidate? {
        let before = history.filter { $0.time >= onset - Self.leadWindow && $0.time < onset - Self.soundWindow }
        // Ладони уже были вместе (сложены, бургер) — пик не от хлопка.
        let resting = before.contains { $0.time >= onset - Self.restWindow && ($0.distance ?? .infinity) <= Self.approachDistance }
        guard !resting else {
            return nil
        }
        let near = history.filter { $0.time >= onset - Self.soundWindow && $0.time <= onset + Self.touchAfter }
        if let together = near.first(where: { ($0.distance ?? .infinity) <= Self.approachDistance }),
           let middle = together.middle, let size = together.size {
            let approached = before.contains { frame in
                frame.palms.contains { $0.distance(to: middle, aspect: frame.aspect) / size >= Self.approachDistance }
            }
            return approached ? GestureCandidate(gesture: .clap, position: middle, size: size) : nil
        }
        guard let wide = before.last(where: { ($0.distance ?? 0) >= Self.wideDistance }),
              let middle = wide.middle, let size = wide.size,
              near.contains(where: { $0.time > wide.time && $0.time <= onset + Self.soundWindow && $0.posed < 2 }) else {
            return nil
        }
        return GestureCandidate(gesture: .clap, position: middle, size: size)
    }

    static func usable(_ hand: HandReading) -> Bool {
        hand.zone.isInside && !hand.tooSmall
    }

    static func pair(_ hands: [HandReading], time: Double, aspect: Double) -> Sample? {
        let usable = hands.filter(Self.usable)
        guard usable.count >= 2 else {
            return nil
        }
        let first = usable[0].pose, second = usable[1].pose
        let size = (first.palmSize(aspect: aspect) + second.palmSize(aspect: aspect)) / 2
        guard size > 0 else {
            return nil
        }
        let a = first.palmCenter, b = second.palmCenter
        return Sample(time: time, distance: a.distance(to: b, aspect: aspect) / size, middle: a.midpoint(with: b), size: size)
    }

    /// Скорость сближения по двум последним замерам, длин ладони в секунду.
    func closingSpeed() -> Double {
        guard track.count >= 2 else {
            return 0
        }
        let last = track[track.count - 1], previous = track[track.count - 2]
        let elapsed = last.time - previous.time
        return elapsed > 0 ? (previous.distance - last.distance) / elapsed : 0
    }

    /// Ладони коснулись: было ли быстрое сближение. Медленное — отказ, без сближения (руки и так рядом) — ничего.
    mutating func touched(at sample: Sample, sound: SoundCue?) -> Outcome? {
        let strict = sound == nil
        let distance = strict ? Self.strictApproachDistance : Self.approachDistance
        let speed = strict ? Self.strictSpeed : Self.minimumSpeed
        // Сближение было (хотя бы мягкое) — дальше решает, быстрое ли оно; не было — руки и так рядом.
        let approaches = track.filter { sample.time > $0.time && $0.distance - sample.distance >= Self.approachDistance }
        track = []
        guard !approaches.isEmpty else {
            return nil
        }
        let fast = approaches.first {
            $0.distance - sample.distance >= distance && ($0.distance - sample.distance) / (sample.time - $0.time) >= speed
        }
        guard let fast else {
            let start = approaches.last?.time ?? sample.time
            return .rejected(Self.candidate(sample), .slowClap, duration: sample.time - start)
        }
        lastTouch = sample.time
        var current = Touch(at: sample, strict: strict, approach: sample.time - fast.time)
        return follow(&current, pair: nil, time: sample.time, sound: sound)
    }

    /// После касания: ждём, пока ладони разойдутся и (с микрофоном) придёт пик звука.
    mutating func follow(_ current: inout Touch, pair: Sample?, time: Double, sound: SoundCue?) -> Outcome? {
        if let pair, pair.distance >= current.at.distance + Self.apartDistance {
            current.apart = true
        }
        if let sound, sound.onsets.contains(where: { abs($0 - current.at.time) <= Self.soundWindow }) {
            current.heard = true
        }
        let candidate = Self.candidate(current.at)
        let elapsed = time - current.at.time
        // Пик звука у касания — хлопок, расходиться не обязательно: сложенные ладони не хлопают, а после хлопка
        // руки часто так и остаются вместе (запись 16:17).
        if current.heard || current.apart && current.strict {
            touch = nil
            return .clap(candidate)
        }
        if !current.apart, elapsed > Self.apartWindow {
            touch = nil
            return .rejected(candidate, .notApart, duration: current.approach)
        }
        if current.apart, !current.heard, elapsed > Self.soundWait {
            touch = nil
            return .rejected(candidate, .noClapSound, duration: current.approach)
        }
        touch = current
        return nil
    }

    static func candidate(_ sample: Sample) -> GestureCandidate {
        GestureCandidate(gesture: .clap, position: sample.middle, size: sample.size)
    }
}
