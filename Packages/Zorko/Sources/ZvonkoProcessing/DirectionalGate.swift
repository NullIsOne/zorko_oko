import Accelerate
import Foundation
import ZorkoCore

/// Направленный шлюз узкого луча. Пространственная маска на массиве Kinect в обычной комнате даёт 3–6 dB:
/// голос соседа издалека приходит в основном отражённым, «отовсюду». Зато у такого звука нет уверенного
/// направления. Шлюз открыт, пока оценки GCC-PHAT уверенно показывают в луч (цель луча ± `tolerance`), и
/// прикрывается на `depthDB`, когда звук есть, а направление не в луче или размытое. В тишине держит последнее
/// состояние — это не экспандер пауз. Цель — направление луча, поэтому в режимах «за мной» и «на звук» шлюз
/// идёт за лучом.
///
/// Решения принимаются по входу, а применяются к выходу, который отстаёт на всю обработку (луч, постфильтр,
/// шумоподавление): этого хватает, чтобы шлюз успел открыться к началу слова. Дополнительно можно задержать
/// выход на `lookahead`. Не потокобезопасен.
///
/// Хвост слова из луча: при затухании направление размывается (отражения), и шлюз прикрывался на конце слова.
/// Поэтому `tailHold` после последней уверенной оценки в луче размытые оценки шлюз не закрывают — только
/// уверенная оценка не из луча (сосед заговорил сразу после).
public final class DirectionalGate {
    public static let confidence = 0.25
    public static let attack: TimeInterval = 0.01
    public static let release: TimeInterval = 0.25
    /// Сколько после уверенной оценки в луче не закрываться на размытых оценках, с.
    public static let tailHold: TimeInterval = 0.3

    /// Насколько прикрывать звук не из луча, dB.
    public var depthDB: Float = -12
    /// Допуск по углу вокруг цели луча, °.
    public var tolerance = 15.0
    /// Задержка выхода для предпросмотра, с (0 — без неё).
    public let lookahead: TimeInterval

    public private(set) var isOpen = true
    public private(set) var gain: Float = 1

    private let sampleRate: Double
    private var delayLine: [Float]
    /// Сколько прошло после последней уверенной оценки в луче, с.
    private var sinceInBeam: TimeInterval = .infinity

    public init(lookahead: TimeInterval = 0, sampleRate: Double = AudioSinkFormat.sampleRate) {
        self.lookahead = lookahead
        self.sampleRate = sampleRate
        delayLine = [Float](repeating: 0, count: Int(lookahead * sampleRate))
    }

    /// Свежая оценка направления (если окно набралось), цель луча и есть ли звук на входе.
    public func update(_ estimate: SoundDirection?, target: Double, speaking: Bool) {
        guard let estimate else {
            return
        }
        let confident = estimate.confidence >= Self.confidence
        if confident, abs(estimate.degrees - target) <= tolerance {
            isOpen = true
            sinceInBeam = 0
        } else if speaking, confident || sinceInBeam >= Self.tailHold {
            isOpen = false
        }
    }

    /// Выход обработки (48 кГц): задержка `lookahead` и плавное усиление шлюза.
    public func process(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else {
            return samples
        }
        sinceInBeam += Double(samples.count) / sampleRate
        var delayed = samples
        if !delayLine.isEmpty {
            delayLine += samples
            delayed = Array(delayLine.prefix(samples.count))
            delayLine.removeFirst(samples.count)
        }
        let target: Float = isOpen ? 1 : powf(10, depthDB / 20)
        let tau = target > gain ? Self.attack : Self.release
        let next = gain + (target - gain) * Float(1 - exp(-Double(samples.count) / sampleRate / tau))
        var start = gain
        var step = (next - gain) / Float(samples.count)
        gain = next
        var ramp = [Float](repeating: 0, count: samples.count)
        vDSP_vramp(&start, &step, &ramp, 1, vDSP_Length(samples.count))
        vDSP_vmul(delayed, 1, ramp, 1, &delayed, 1, vDSP_Length(samples.count))
        return delayed
    }

    public func reset() {
        isOpen = true
        gain = 1
        sinceInBeam = .infinity
        delayLine = [Float](repeating: 0, count: delayLine.count)
    }
}
