import CoreGraphics
import Foundation
import ZorkoCore

/// Синтетические позы рук числами — без картинок и без лица владельца. Рука строится в своих координатах
/// (единица — длина ладони от запястья до основания среднего пальца, ось y — куда смотрят пальцы, ось x —
/// в сторону большого пальца), затем поворачивается, масштабируется и ставится в кадр.
public enum SyntheticHands {
    public enum Thumb: Sendable {
        /// Прижат поперёк ладони.
        case folded
        /// Отставлен вбок и вверх (открытая ладонь).
        case extended
        /// Вытянут вдоль оси x руки: при повороте −90° смотрит вверх (👍).
        case side
    }

    /// Рука в кадре.
    /// - `fingers`: разогнуты ли указательный, средний, безымянный и мизинец;
    /// - `wrist`: запястье в долях кадра (начало слева сверху);
    /// - `size`: длина ладони в долях высоты кадра;
    /// - `rotation`: поворот, градусы; 0 — пальцы вверх, −90 — пальцы влево (большой палец вверх);
    /// - `aspect`: ширина кадра к высоте;
    /// - `mirrored`: рука отражена по своей оси пальцев (большой палец с другой стороны) — та же рука другой
    ///   стороной к камере. Правая рука без отражения повёрнута к камере ладонью, левая — тыльной стороной.
    public static func hand(fingers: [Bool], thumb: Thumb, wrist: CGPoint = CGPoint(x: 0.5, y: 0.7),
                            size: Double = 0.15, rotation: Double = 0, aspect: Double = 4.0 / 3,
                            chirality: HandPose.Chirality = .unknown, mirrored: Bool = false, depth: Double? = nil,
                            confidence: Double = 0.9) -> HandPose {
        precondition(fingers.count == 4, "четыре пальца кроме большого")
        var local: [CGPoint] = [CGPoint(x: 0, y: 0)]
        local += thumbPoints(thumb)
        for (index, base) in fingerBases.enumerated() {
            local += fingerPoints(base: base, lengths: fingerLengths[index], extended: fingers[index])
        }
        if mirrored {
            local = local.map { CGPoint(x: -$0.x, y: $0.y) }
        }
        let angle = rotation * .pi / 180
        // Ось пальцев и ось большого пальца в кадре (y вниз).
        let up = CGVector(dx: sin(angle), dy: -cos(angle))
        let side = CGVector(dx: cos(angle), dy: sin(angle))
        let points = local.map { point in
            BodyPoint(x: wrist.x + size * (point.x * side.dx + point.y * up.dx) / aspect,
                      y: wrist.y + size * (point.x * side.dy + point.y * up.dy), confidence: 0.9)
        }
        return HandPose(points: points, confidence: confidence, chirality: chirality, depth: depth)
    }

    /// 👍: пальцы влево от запястья; `mirrored` — вправо.
    public static func thumbsUp(wrist: CGPoint = CGPoint(x: 0.5, y: 0.7), size: Double = 0.15, tilt: Double = 0,
                                aspect: Double = 4.0 / 3, mirrored: Bool = false, depth: Double? = nil) -> HandPose {
        hand(fingers: [false, false, false, false], thumb: .side, wrist: wrist, size: size,
             rotation: mirrored ? 90 - tilt : -90 + tilt, aspect: aspect, mirrored: mirrored, depth: depth)
    }

    /// ✌️; по умолчанию сторона руки неизвестна (`chirality` .unknown) и считается ладонью к камере.
    public static func victory(wrist: CGPoint = CGPoint(x: 0.5, y: 0.7), size: Double = 0.15, rotation: Double = 0,
                               aspect: Double = 4.0 / 3, chirality: HandPose.Chirality = .unknown,
                               mirrored: Bool = false, depth: Double? = nil) -> HandPose {
        hand(fingers: [true, true, false, false], thumb: .folded, wrist: wrist, size: size, rotation: rotation,
             aspect: aspect, chirality: chirality, mirrored: mirrored, depth: depth)
    }

    public static func palm(wrist: CGPoint = CGPoint(x: 0.5, y: 0.7), size: Double = 0.15, rotation: Double = 0,
                            aspect: Double = 4.0 / 3, depth: Double? = nil) -> HandPose {
        hand(fingers: [true, true, true, true], thumb: .extended, wrist: wrist, size: size, rotation: rotation,
             aspect: aspect, depth: depth)
    }

    public static func fist(wrist: CGPoint = CGPoint(x: 0.5, y: 0.7), size: Double = 0.15, rotation: Double = 0,
                            aspect: Double = 4.0 / 3, depth: Double? = nil) -> HandPose {
        hand(fingers: [false, false, false, false], thumb: .folded, wrist: wrist, size: size, rotation: rotation,
             aspect: aspect, depth: depth)
    }

    /// `count` пальцев (0…5) на одной руке: сначала указательный, средний, безымянный, мизинец, пятый — большой.
    public static func counting(_ count: Int, wrist: CGPoint = CGPoint(x: 0.5, y: 0.7), size: Double = 0.15,
                                rotation: Double = 0, aspect: Double = 4.0 / 3, depth: Double? = nil) -> HandPose {
        let fingers = (0 ..< 4).map { $0 < min(count, 4) }
        return hand(fingers: fingers, thumb: count >= 5 ? .extended : .folded, wrist: wrist, size: size,
                    rotation: rotation, aspect: aspect, depth: depth)
    }

    /// Сердечко двумя руками вокруг `center`: кончики указательных сведены сверху, больших — снизу.
    public static func heart(center: CGPoint = CGPoint(x: 0.5, y: 0.5), size: Double = 0.15, aspect: Double = 4.0 / 3,
                             depth: Double? = nil, gap: Double = 0.05) -> [HandPose] {
        [-1.0, 1.0].map { sign in
            let wrist = CGPoint(x: center.x + sign * size * 0.9 / aspect, y: center.y + size * 1.1)
            var hand = hand(fingers: [true, false, false, false], thumb: .extended, wrist: wrist, size: size,
                            rotation: -sign * 30, aspect: aspect, depth: depth)
            let offset = sign * size * gap / aspect
            hand[.indexTip] = BodyPoint(x: center.x + offset, y: center.y - size * 0.5, confidence: 0.9)
            hand[.indexDIP] = BodyPoint(x: center.x + sign * size * 0.3 / aspect, y: center.y - size * 0.6, confidence: 0.9)
            hand[.thumbTip] = BodyPoint(x: center.x + offset, y: center.y + size * 0.5, confidence: 0.9)
            hand[.thumbIP] = BodyPoint(x: center.x + sign * size * 0.25 / aspect, y: center.y + size * 0.55, confidence: 0.9)
            return hand
        }
    }

    /// Плечи шириной `width` (доли ширины кадра) с серединой в `center`.
    public static func body(center: CGPoint = CGPoint(x: 0.5, y: 0.55), width: Double = 0.35,
                            depth: Double? = nil) -> BodyAnchors {
        BodyAnchors(leftShoulder: BodyPoint(x: center.x + width / 2, y: center.y),
                    rightShoulder: BodyPoint(x: center.x - width / 2, y: center.y),
                    neck: BodyPoint(x: center.x, y: center.y - 0.03),
                    nose: BodyPoint(x: center.x, y: center.y - 0.15), depth: depth)
    }
}

// MARK: - Private

private extension SyntheticHands {
    /// Основания указательного, среднего, безымянного и мизинца.
    static let fingerBases: [CGPoint] = [
        CGPoint(x: 0.35, y: 1), CGPoint(x: 0.1, y: 1), CGPoint(x: -0.15, y: 0.97), CGPoint(x: -0.38, y: 0.9),
    ]

    /// Длины фаланг от основания к кончику.
    static let fingerLengths: [[Double]] = [[0.45, 0.25, 0.22], [0.5, 0.28, 0.24], [0.45, 0.26, 0.22], [0.35, 0.2, 0.18]]

    static func thumbPoints(_ thumb: Thumb) -> [CGPoint] {
        switch thumb {
        case .folded:
            [CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.45, y: 0.45), CGPoint(x: 0.3, y: 0.65), CGPoint(x: 0.1, y: 0.7)]
        case .extended:
            [CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.55, y: 0.4), CGPoint(x: 0.75, y: 0.55), CGPoint(x: 0.9, y: 0.7)]
        case .side:
            [CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.6, y: 0.25), CGPoint(x: 0.85, y: 0.3), CGPoint(x: 1.1, y: 0.32)]
        }
    }

    /// Разогнутый палец — прямо вдоль оси y; согнутый — средний сустав чуть выше основания, кончик загнут к ладони.
    static func fingerPoints(base: CGPoint, lengths: [Double], extended: Bool) -> [CGPoint] {
        guard extended else {
            return [base, CGPoint(x: base.x, y: base.y + 0.25), CGPoint(x: base.x, y: base.y + 0.05),
                    CGPoint(x: base.x, y: base.y - 0.2)]
        }
        let pip = base.y + lengths[0], dip = pip + lengths[1]
        return [base, CGPoint(x: base.x, y: pip), CGPoint(x: base.x, y: dip), CGPoint(x: base.x, y: dip + lengths[2])]
    }
}
