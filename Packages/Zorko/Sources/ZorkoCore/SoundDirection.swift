import Foundation

/// Направление на источник звука по горизонтали: 0° — прямо перед устройством, положительный угол — вправо
/// с точки зрения человека перед Kinect (знак сверяется на устройстве, см. `MicArrayGeometry`).
public struct SoundDirection: Sendable, Equatable {
    /// −90…90°.
    public var degrees: Double
    /// Насколько уверенно: пик GCC-PHAT 0…1.
    public var confidence: Double

    public init(degrees: Double, confidence: Double) {
        self.degrees = degrees
        self.confidence = confidence
    }
}

/// Где голова человека в кадре по горизонтали, в той же системе углов, что `SoundDirection`. Отдаёт приложение
/// (Zorko Oko: Vision по кадру камеры), звук берёт его для режима луча «за мной». Без картинки (Zvonko) его нет.
public protocol HeadDirectionProvider: AnyObject, Sendable {
    /// Угол головы, °; nil — лица давно не видно.
    var headDegrees: Double? { get }
}
