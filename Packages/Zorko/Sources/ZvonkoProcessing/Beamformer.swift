import Accelerate
import Foundation
import ZorkoCore

/// Режим луча массива микрофонов (Kinect).
public enum BeamMode: String, Codable, CaseIterable, Sendable {
    /// Без луча: все микрофоны поровну (как в шаге 5).
    case off
    /// Луч прямо перед устройством.
    case straight
    /// Луч на звук: туда, откуда говорят (по GCC-PHAT, только по речи).
    case followSound
    /// Луч за человеком: по положению головы в кадре (нужна картинка).
    case followMe

    public var title: String {
        switch self {
        case .off: "Выкл"
        case .straight: "Прямо"
        case .followSound: "На звук"
        case .followMe: "За мной"
        }
    }
}

/// Луч delay-and-sum: каждый микрофон задерживается так, чтобы звук с направления луча сложился в фазе,
/// а с других направлений — с разной фазой и тише. Задержки дробные (`FractionalDelay`): при 16 кГц разница
/// между крайними микрофонами Kinect всего ±10 сэмплов. Ширина луча — доля обычной смеси всех микрофонов
/// в выходе (0 — только луч, 1 — без луча). Не потокобезопасен.
public final class Beamformer {
    public let geometry: MicArrayGeometry
    public let sampleRate: Double
    /// Направление луча, °.
    public private(set) var steering: Double = 0
    /// 0…1: 0 — узкий (только луч), 1 — широкий (обычная смесь).
    public var width: Float = 0

    private var delays: [FractionalDelay]
    private var omniDelay: FractionalDelay
    /// Постоянная добавка к задержкам, чтобы все были неотрицательными.
    private let offset: Double

    public init(geometry: MicArrayGeometry = .kinect, sampleRate: Double = 16000) {
        self.geometry = geometry
        self.sampleRate = sampleRate
        let maxPosition = geometry.positions.map(abs).max() ?? 0
        offset = (maxPosition / MicArrayGeometry.speedOfSound * sampleRate).rounded(.up) + 1
        delays = geometry.positions.indices.map { _ in FractionalDelay(delay: 0) }
        omniDelay = FractionalDelay(delay: offset)
        steer(to: 0)
    }

    /// Повернуть луч. Микрофон, до которого звук с этого направления доходит раньше, задерживается сильнее.
    public func steer(to degrees: Double) {
        steering = min(max(degrees, -90), 90)
        for index in delays.indices {
            let arrival = geometry.arrivalDelay(index: index, degrees: steering, sampleRate: sampleRate)
            delays[index].setDelay(offset - arrival)
        }
    }

    /// Кусок с каналами массива (чередуются) → моно той же длины. Задержка выхода — `offset + baseDelay` сэмплов.
    public func process(_ chunk: AudioChunk) -> [Float] {
        let channels = geometry.positions.count
        guard chunk.channelCount == channels else {
            return AudioMix.mono(chunk)
        }
        let frames = chunk.frameCount
        var beam = [Float](repeating: 0, count: frames)
        var channel = [Float](repeating: 0, count: frames)
        for index in 0 ..< channels {
            chunk.samples.withUnsafeBufferPointer { input in
                guard let base = input.baseAddress else {
                    return
                }
                var zero: Float = 0
                vDSP_vsadd(base + index, vDSP_Stride(channels), &zero, &channel, 1, vDSP_Length(frames))
            }
            let delayed = delays[index].process(channel)
            vDSP_vadd(beam, 1, delayed, 1, &beam, 1, vDSP_Length(frames))
        }
        var scale = 1 / Float(channels)
        vDSP_vsmul(beam, 1, &scale, &beam, 1, vDSP_Length(frames))
        guard width > 0 else {
            omniDelay.discard(AudioMix.mono(chunk))
            return beam
        }
        let omni = omniDelay.process(AudioMix.mono(chunk))
        var beamWeight = 1 - width
        var omniWeight = width
        vDSP_vsmsma(beam, 1, &beamWeight, omni, 1, &omniWeight, &beam, 1, vDSP_Length(frames))
        return beam
    }

    /// Задержка выхода луча, с.
    public var latency: TimeInterval { (offset + FractionalDelay.baseDelay) / sampleRate }
}

extension FractionalDelay {
    /// Прогнать кусок, не возвращая результат (держим историю в актуальном состоянии).
    mutating func discard(_ input: [Float]) {
        _ = process(input)
    }
}
