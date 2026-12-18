import Foundation

/// Смена голоса (последний шаг конвейера, после чистки и автоусиления). Громкость для приватности в кадре
/// считается до неё, поэтому эффекты картинки не зависят от выбора голоса.
public enum VoiceEffect: String, Codable, CaseIterable, Sendable {
    case off
    /// Выше или ниже на `pitchSemitones`.
    case pitch
    /// Ниже, со сдвигом форманты и лёгким искажением: голос трудно узнать.
    case anonymous
    /// Кольцевая модуляция и металлический гребёнчатый фильтр.
    case robot
    /// Эхо и реверберация зала.
    case hall

    public var title: String {
        switch self {
        case .off: "Выкл"
        case .pitch: "Выше / ниже"
        case .anonymous: "Аноним"
        case .robot: "Робот"
        case .hall: "Эхо и зал"
        }
    }
}

/// Сдвиг высоты с малой задержкой: линия задержки с двумя «головками» чтения, которые идут со скоростью
/// 2^(n/12) и сменяют друг друга с плавным перекрёстным затуханием (окно `window`). Форманты сдвигаются вместе
/// с высотой (для «Анонима» это и нужно). Задержка — от 0 до `window`, в среднем половина. Не потокобезопасен.
public final class PitchShifter {
    public static let window: TimeInterval = 0.03

    public let sampleRate: Double
    public var semitones: Double = 0 {
        didSet { ratio = pow(2, semitones / 12) }
    }

    private var ratio = 1.0
    private let windowSamples: Double
    private var buffer: [Float]
    private var writeIndex = 0
    /// Фаза 0…1 первой головки; вторая — со сдвигом на половину окна.
    private var phase = 0.0

    public init(sampleRate: Double = 48000) {
        self.sampleRate = sampleRate
        windowSamples = (Self.window * sampleRate).rounded()
        buffer = [Float](repeating: 0, count: Int(windowSamples) * 4)
    }

    /// Наибольшая задержка, которую даёт сдвиг высоты, с.
    public var latency: TimeInterval { Self.window }

    public func process(_ input: [Float]) -> [Float] {
        guard abs(ratio - 1) > 1e-6 else {
            for sample in input {
                write(sample)
            }
            return input
        }
        let count = buffer.count
        // За сэмпл задержка головки меняется на (1 − ratio): ниже — растёт, выше — уменьшается.
        let step = (1 - ratio) / windowSamples
        var output = [Float](repeating: 0, count: input.count)
        for index in input.indices {
            write(input[index])
            phase += step
            phase -= phase.rounded(.down)
            var sum: Float = 0
            for head in 0 ..< 2 {
                var headPhase = phase + Double(head) * 0.5
                headPhase -= headPhase.rounded(.down)
                let delay = 1 + headPhase * windowSamples
                // Окно Ханна по фазе: головка тише всего, когда перескакивает.
                let gain = Float(0.5 - 0.5 * cos(2 * .pi * headPhase))
                var position = Double(writeIndex) - delay
                if position < 0 {
                    position += Double(count)
                }
                let base = Int(position)
                let fraction = Float(position - Double(base))
                let first = buffer[base % count]
                let second = buffer[(base + 1) % count]
                sum += gain * (first + (second - first) * fraction)
            }
            output[index] = sum
        }
        return output
    }

    func write(_ sample: Float) {
        buffer[writeIndex] = sample
        writeIndex = (writeIndex + 1) % buffer.count
    }
}

/// Смена голоса целиком: сдвиг высоты, «Аноним», «Робот», «Эхо и зал». Не потокобезопасен.
public final class VoiceChanger {
    public let sampleRate: Double
    public var effect: VoiceEffect = .off {
        didSet {
            if effect != oldValue {
                reset()
            }
        }
    }

    /// Сдвиг для режима «Выше / ниже», полутонов (−12…12).
    public var semitones: Double = 0

    public static let semitoneRange: ClosedRange<Double> = -12 ... 12
    /// «Аноним»: на столько полутонов ниже.
    public static let anonymousSemitones = -4.0
    /// Несущая «Робота», Гц.
    public static let robotCarrier = 70.0

    private let shifter: PitchShifter
    private var carrierPhase = 0.0
    private var comb: [Float]
    private var combIndex = 0
    private var lowpass: Float = 0
    private var echo: [Float]
    private var echoIndex = 0
    private var reverb: Reverb

    public init(sampleRate: Double = 48000) {
        self.sampleRate = sampleRate
        shifter = PitchShifter(sampleRate: sampleRate)
        comb = [Float](repeating: 0, count: Int(sampleRate * 0.006))
        echo = [Float](repeating: 0, count: Int(sampleRate * 0.22))
        reverb = Reverb(sampleRate: sampleRate)
    }

    /// Задержка, которую добавляет эффект, с (эхо и зал — без задержки прямого звука).
    public var latency: TimeInterval {
        switch effect {
        case .pitch, .anonymous: shifter.latency
        case .off, .robot, .hall: 0
        }
    }

    public func process(_ input: [Float]) -> [Float] {
        switch effect {
        case .off:
            return input
        case .pitch:
            shifter.semitones = min(max(semitones, Self.semitoneRange.lowerBound), Self.semitoneRange.upperBound)
            return shifter.process(input)
        case .anonymous:
            shifter.semitones = Self.anonymousSemitones
            return anonymize(shifter.process(input))
        case .robot:
            return robotize(input)
        case .hall:
            return hall(input)
        }
    }

    public func reset() {
        carrierPhase = 0
        comb = [Float](repeating: 0, count: comb.count)
        echo = [Float](repeating: 0, count: echo.count)
        lowpass = 0
        reverb = Reverb(sampleRate: sampleRate)
    }
}

// MARK: - Private

private extension VoiceChanger {
    /// Лёгкое искажение (tanh) и срез верхов: тембр меньше похож на исходный.
    func anonymize(_ input: [Float]) -> [Float] {
        let k = Float(1 - exp(-2 * .pi * 3500 / sampleRate))
        return input.map { sample in
            let driven = tanhf(sample * 2.2) / 2.2 * 1.1
            lowpass += (driven - lowpass) * k
            return lowpass
        }
    }

    /// Кольцевая модуляция несущей 70 Гц плюс короткий гребёнчатый фильтр (6 мс, отклик 0,5) — «металл».
    func robotize(_ input: [Float]) -> [Float] {
        let increment = 2 * .pi * Self.robotCarrier / sampleRate
        return input.map { sample in
            let modulated = sample * Float(sin(carrierPhase))
            carrierPhase += increment
            if carrierPhase > 2 * .pi {
                carrierPhase -= 2 * .pi
            }
            let delayed = comb[combIndex]
            let output = modulated + 0.5 * delayed
            comb[combIndex] = output
            combIndex = (combIndex + 1) % comb.count
            return output
        }
    }

    /// Эхо 220 мс (затухание 0,35) плюс реверберация зала.
    func hall(_ input: [Float]) -> [Float] {
        input.map { sample in
            let delayed = echo[echoIndex]
            echo[echoIndex] = sample + delayed * 0.35
            echoIndex = (echoIndex + 1) % echo.count
            let wet = reverb.process(sample)
            return sample + 0.35 * delayed + 0.3 * wet
        }
    }
}

/// Реверберация Шрёдера: четыре гребёнчатых фильтра параллельно и два всепропускающих последовательно.
struct Reverb {
    private var combs: [[Float]]
    private var combIndices: [Int]
    private var allpasses: [[Float]]
    private var allpassIndices: [Int]

    init(sampleRate: Double) {
        let scale = sampleRate / 44100
        combs = [1557, 1617, 1491, 1422].map { [Float](repeating: 0, count: Int(Double($0) * scale)) }
        combIndices = [0, 0, 0, 0]
        allpasses = [225, 556].map { [Float](repeating: 0, count: Int(Double($0) * scale)) }
        allpassIndices = [0, 0]
    }

    mutating func process(_ sample: Float) -> Float {
        var sum: Float = 0
        for index in combs.indices {
            let delayed = combs[index][combIndices[index]]
            combs[index][combIndices[index]] = sample + delayed * 0.78
            combIndices[index] = (combIndices[index] + 1) % combs[index].count
            sum += delayed
        }
        var output = sum / 4
        for index in allpasses.indices {
            let delayed = allpasses[index][allpassIndices[index]]
            let input = output + delayed * 0.5
            allpasses[index][allpassIndices[index]] = input
            allpassIndices[index] = (allpassIndices[index] + 1) % allpasses[index].count
            output = delayed - input * 0.5
        }
        return output
    }
}
