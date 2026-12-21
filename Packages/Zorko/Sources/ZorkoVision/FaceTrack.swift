import CoreGraphics
import Foundation
import ZorkoCore

/// Глаза и рот между запусками Vision: последние ориентиры держатся и сглаживаются, а не гаснут на кадре без
/// результата. Гаснут только после `holdTime` подряд без лица и плавно (`fadeOut`), появляются тоже плавно
/// (`fadeIn`). Не потокобезопасен.
public struct FaceTrack: Sendable {
    public static let holdTime: TimeInterval = 0.5
    public static let fadeIn: TimeInterval = 0.15
    public static let fadeOut: TimeInterval = 0.25
    /// Доля нового результата при сглаживании точек (остальное — прежние).
    public static let smoothing: CGFloat = 0.6
    /// Лицо прыгнуло дальше этого (доли кадра) — не сглаживаем, ставим сразу.
    public static let jump: CGFloat = 0.1

    private var smoothed: FaceFeatures?
    private var lastSeenAt: TimeInterval?
    private var firstSeenAt: TimeInterval = 0

    public init() {}

    /// Результат запуска Vision: ориентиры или nil — лицо не нашлось.
    public mutating func update(_ features: FaceFeatures?, now: TimeInterval) {
        guard let features else {
            return
        }
        if let lastSeenAt, now - lastSeenAt <= Self.holdTime + Self.fadeOut, let previous = smoothed {
            smoothed = Self.blend(previous, features)
        } else {
            smoothed = features
            firstSeenAt = now
        }
        lastSeenAt = now
    }

    /// Что показать в момент `now`.
    public func current(now: TimeInterval) -> FaceFeatures? {
        guard var features = smoothed, let lastSeenAt else {
            return nil
        }
        let age = now - lastSeenAt
        guard age < Self.holdTime + Self.fadeOut else {
            return nil
        }
        let appear = min(max((now - firstSeenAt) / Self.fadeIn, 0), 1)
        let disappear = age < Self.holdTime ? 1 : 1 - (age - Self.holdTime) / Self.fadeOut
        features.opacity = min(appear, disappear)
        return features
    }

    public mutating func reset() {
        smoothed = nil
        lastSeenAt = nil
    }

    static func blend(_ old: FaceFeatures, _ new: FaceFeatures) -> FaceFeatures {
        guard old.leftEye.count == new.leftEye.count, old.rightEye.count == new.rightEye.count,
              old.lips.count == new.lips.count, distance(center(old.lips), center(new.lips)) < jump
        else {
            return new
        }
        func mix(_ a: [CGPoint], _ b: [CGPoint]) -> [CGPoint] {
            zip(a, b).map { CGPoint(x: $0.x + ($1.x - $0.x) * smoothing, y: $0.y + ($1.y - $0.y) * smoothing) }
        }
        return FaceFeatures(leftEye: mix(old.leftEye, new.leftEye), rightEye: mix(old.rightEye, new.rightEye),
                            lips: mix(old.lips, new.lips))
    }

    static func center(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else {
            return .zero
        }
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
