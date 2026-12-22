import CoreGraphics
import ZorkoCore

/// Почему рука вне активной зоны.
public enum ZoneReason: String, Sendable, Codable, CaseIterable {
    /// Ладонь не вынесена вперёд от тела.
    case notForward
    /// Ладонь дальше вытянутой руки от тела или сбоку от него: это не своя рука (сосед, отражение).
    case notOwnHand
    /// У ладони нет глубины.
    case noDepth
    /// Тела (плеч и их глубины) не видно.
    case noBody
}

public enum ZoneVerdict: Sendable, Equatable, Codable {
    case inside
    case outside(ZoneReason)

    public var isInside: Bool { self == .inside }
}

/// Активная зона: где рука должна быть, чтобы жест считался, — против ложных срабатываний от обычной
/// жестикуляции. На Kinect — по глубине (`DepthActiveZone`); вебку потом добавим другой реализацией,
/// распознаватель не меняется.
public protocol ActiveZone: Sendable {
    /// В зоне ли рука. `wasInside` — была ли она в зоне в прошлый раз (для гистерезиса); `companion` — другая
    /// рука уже в зоне (жесты двумя руками), этой хватает меньшего выноса.
    func verdict(for hand: HandPose, body: BodyAnchors?, aspect: Double, wasInside: Bool, companion: Bool) -> ZoneVerdict
    /// Где по кадру могут быть руки этого тела (доли кадра) — рамка для превью «Скелет»; nil — тела нет.
    func region(body: BodyAnchors?, aspect: Double) -> CGRect?
}

/// Зона по глубине Kinect: ладонь на `forward` (20 см) и больше ближе тела, с гистерезисом `hysteresis` (5 см):
/// раз вошла — выходит, только отойдя ближе 15 см к телу. Второй руке, когда первая уже в зоне, хватает
/// `companionForward` (10 см): при счёте двумя руками вторую выносят меньше (запись 22.12). Рука своего тела:
/// не дальше вытянутой руки (`maximumForward`) и по кадру не дальше размаха рук от плеч (`region`).
public struct DepthActiveZone: ActiveZone, Equatable {
    /// Насколько ладонь должна быть ближе тела, м.
    public var forward: Double
    public var hysteresis: Double
    /// Вынос второй руки, когда первая уже в зоне, м.
    public var companionForward: Double
    /// Дальше этого перед телом своей ладони быть не может, м.
    public var maximumForward: Double
    /// Размах рук от середины плеч по горизонтали, в ширинах плеч.
    public var reach: Double

    public init(forward: Double = 0.2, hysteresis: Double = 0.05, companionForward: Double = 0.1, maximumForward: Double = 0.85,
                reach: Double = 1.8) {
        self.forward = forward
        self.hysteresis = hysteresis
        self.companionForward = companionForward
        self.maximumForward = maximumForward
        self.reach = reach
    }

    public func verdict(for hand: HandPose, body: BodyAnchors?, aspect: Double, wasInside: Bool,
                        companion: Bool = false) -> ZoneVerdict {
        guard let handDepth = hand.depth else {
            return .outside(.noDepth)
        }
        guard let body, let bodyDepth = body.depth, let region = region(body: body, aspect: aspect) else {
            return .outside(.noBody)
        }
        let ahead = bodyDepth - handDepth
        guard ahead <= maximumForward, region.contains(hand.palmCenter) else {
            return .outside(.notOwnHand)
        }
        var threshold = wasInside ? forward - hysteresis : forward
        if companion {
            threshold = min(threshold, companionForward)
        }
        return ahead >= threshold ? .inside : .outside(.notForward)
    }

    /// Прямоугольник вокруг плеч: по горизонтали `reach` ширин плеч в каждую сторону, по вертикали
    /// от 2,5 ширин плеч над плечами до 2 ширин под ними.
    public func region(body: BodyAnchors?, aspect: Double) -> CGRect? {
        guard let body, let center = body.center else {
            return nil
        }
        // Если плечо одно, ширину плеч берём типичную: треть высоты кадра.
        let shoulders = body.shoulderWidth > 0 ? body.shoulderWidth : 0.33 / aspect
        let shouldersInHeight = shoulders * aspect
        let halfWidth = shoulders * reach
        return CGRect(x: center.x - halfWidth, y: center.y - shouldersInHeight * 2.5,
                      width: halfWidth * 2, height: shouldersInHeight * 4.5)
    }
}
