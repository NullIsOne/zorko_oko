import Accelerate
import Foundation

/// Параметры смены голоса. Встроенные пресеты («Робот», «Эхо и зал», «Аноним», «Пискля») — те же параметры,
/// заданные заранее; свои пресеты пользователь сохраняет сам.
public struct VoiceParameters: Codable, Equatable, Sendable {
    /// Высота, полутонов.
    public var pitch = 0.0
    /// Форманта (тембр, «размер головы») отдельно от высоты, полутонов.
    public var formant = 0.0
    /// Искажение 0…1.
    public var distortion = 0.0
    /// Кольцевая модуляция: частота несущей, Гц, и доля в смеси 0…1.
    public var ringFrequency = 70.0
    public var ringMix = 0.0
    /// Эхо: задержка, с; затухание (обратная связь) 0…0,9; доля в смеси 0…1.
    public var echoDelay = 0.25
    public var echoFeedback = 0.35
    public var echoMix = 0.0
    /// Зал: размер 0…1 и доля в смеси 0…1.
    public var hallSize = 0.5
    public var hallMix = 0.0
    /// Срез низов и верхов, Гц (на краях диапазона — без среза).
    public var lowCut = 20.0
    public var highCut = 20000.0

    public init() {}

    public static let neutral = VoiceParameters()

    public static let pitchRange: ClosedRange<Double> = -12 ... 12
    public static let formantRange: ClosedRange<Double> = -8 ... 8
    public static let ringFrequencyRange: ClosedRange<Double> = 20 ... 400
    public static let echoDelayRange: ClosedRange<Double> = 0.005 ... 0.6
    public static let echoFeedbackRange: ClosedRange<Double> = 0 ... 0.9
    public static let lowCutRange: ClosedRange<Double> = 20 ... 600
    public static let highCutRange: ClosedRange<Double> = 2000 ... 20000

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = VoiceParameters()
        pitch = try container.decodeIfPresent(Double.self, forKey: .pitch) ?? defaults.pitch
        formant = try container.decodeIfPresent(Double.self, forKey: .formant) ?? defaults.formant
        distortion = try container.decodeIfPresent(Double.self, forKey: .distortion) ?? defaults.distortion
        ringFrequency = try container.decodeIfPresent(Double.self, forKey: .ringFrequency) ?? defaults.ringFrequency
        ringMix = try container.decodeIfPresent(Double.self, forKey: .ringMix) ?? defaults.ringMix
        echoDelay = try container.decodeIfPresent(Double.self, forKey: .echoDelay) ?? defaults.echoDelay
        echoFeedback = try container.decodeIfPresent(Double.self, forKey: .echoFeedback) ?? defaults.echoFeedback
        echoMix = try container.decodeIfPresent(Double.self, forKey: .echoMix) ?? defaults.echoMix
        hallSize = try container.decodeIfPresent(Double.self, forKey: .hallSize) ?? defaults.hallSize
        hallMix = try container.decodeIfPresent(Double.self, forKey: .hallMix) ?? defaults.hallMix
        lowCut = try container.decodeIfPresent(Double.self, forKey: .lowCut) ?? defaults.lowCut
        highCut = try container.decodeIfPresent(Double.self, forKey: .highCut) ?? defaults.highCut
    }

    /// Нужен ли сдвиг высоты или форманты.
    public var shiftsPitch: Bool { abs(pitch) > 0.01 || abs(formant) > 0.01 }
}

/// Пресет голоса: встроенный или свой.
public struct VoicePreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var parameters: VoiceParameters
    public var isBuiltIn: Bool

    public init(id: String = UUID().uuidString, name: String, parameters: VoiceParameters, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.parameters = parameters
        self.isBuiltIn = isBuiltIn
    }

    public static let robot: VoicePreset = {
        var parameters = VoiceParameters()
        parameters.ringFrequency = 70
        parameters.ringMix = 1
        // Короткое эхо с сильной обратной связью — «металл».
        parameters.echoDelay = 0.006
        parameters.echoFeedback = 0.5
        parameters.echoMix = 0.5
        return VoicePreset(id: "builtin.robot", name: "Робот", parameters: parameters, isBuiltIn: true)
    }()

    public static let echoHall: VoicePreset = {
        var parameters = VoiceParameters()
        parameters.echoDelay = 0.22
        parameters.echoFeedback = 0.35
        parameters.echoMix = 0.35
        parameters.hallSize = 0.7
        parameters.hallMix = 0.3
        return VoicePreset(id: "builtin.hall", name: "Эхо и зал", parameters: parameters, isBuiltIn: true)
    }()

    public static let anonymous: VoicePreset = {
        var parameters = VoiceParameters()
        parameters.pitch = -4
        parameters.formant = -3
        parameters.distortion = 0.3
        parameters.highCut = 3500
        return VoicePreset(id: "builtin.anonymous", name: "Аноним", parameters: parameters, isBuiltIn: true)
    }()

    /// Как «Аноним», но вверх: выше и с формантой вверх.
    public static let squeaky: VoicePreset = {
        var parameters = VoiceParameters()
        parameters.pitch = 5
        parameters.formant = 4
        parameters.distortion = 0.15
        parameters.lowCut = 150
        return VoicePreset(id: "builtin.squeaky", name: "Пискля", parameters: parameters, isBuiltIn: true)
    }()

    public static let builtIns: [VoicePreset] = [robot, echoHall, anonymous, squeaky]
}

/// Сдвиг высоты и форманты по отдельности (TD-PSOLA). Период основного тона ищется автокорреляцией
/// (раз в 10 мс по прореженному в 4 раза сигналу), грани длиной в два периода берутся у текущего места
/// и раскладываются с шагом `период / высота`: так меняется высота. Каждая грань читается со скоростью
/// `форманта`: так сдвигаются форманты. Соседние грани берутся с шагом, кратным периоду, поэтому складываются
/// в фазе — без провалов и «бульканья» сдвига двумя головками (из-за него на ±12 полутонов голос почти пропадал).
/// Задержка постоянная, `latencyFrames` (~33 мс). Не потокобезопасен.
public final class PsolaShifter {
    public let sampleRate: Double
    public var pitchRatio = 1.0
    public var formantRatio = 1.0

    /// Основной тон от 80 до 800 Гц.
    let minPeriod: Int
    let maxPeriod: Int
    /// Без тона (шипящие, шум) — короткие грани.
    let unvoicedPeriod: Double
    public let latencyFrames: Int

    private let size = 16384
    private var input: [Float]
    private var accumulator: [Float]
    private var weights: [Float]
    private var written = 0
    private var nextMark = 0.0
    private var lastAnalysis: Double?
    private var period: Double
    private var sinceEstimate = 0
    /// Рабочие буферы граней (без выделения памяти на каждую грань).
    private var table: [Float] = []
    private var positions: [Float] = []
    private var grain: [Float] = []
    private var cachedHalf = 0
    private var cachedWindow: [Float] = []
    private var recent: [Float] = []
    private var decimated: [Float] = []
    private var correlations: [Float] = []
    private var energies: [Float] = []

    public init(sampleRate: Double = 48000) {
        self.sampleRate = sampleRate
        minPeriod = Int(sampleRate / 800)
        maxPeriod = Int(sampleRate / 80)
        unvoicedPeriod = sampleRate * 0.005
        period = unvoicedPeriod
        // Грань читает до периода × форманта в каждую сторону от центра, центр — у отметки синтеза.
        latencyFrames = Int(Double(maxPeriod) * (1 + 1.6)) + 32
        input = [Float](repeating: 0, count: size)
        accumulator = [Float](repeating: 0, count: size)
        weights = [Float](repeating: 0, count: size)
    }

    public var latency: TimeInterval { Double(latencyFrames) / sampleRate }

    public func process(_ samples: [Float]) -> [Float] {
        var output = [Float](repeating: 0, count: samples.count)
        let block = Int(sampleRate / 100)
        var offset = 0
        while offset < samples.count {
            let count = min(block, samples.count - offset)
            write(samples, from: offset, count: count)
            sinceEstimate += count
            if sinceEstimate >= block {
                sinceEstimate = 0
                period = estimatePeriod() ?? unvoicedPeriod
            }
            // Выход отстаёт от входа на `latencyFrames`: все грани, задевающие его, уже разложены.
            let end = written - latencyFrames
            while nextMark <= Double(end + Int(period)) {
                addGrain(at: nextMark)
                nextMark += max(1, period / pitchRatio)
            }
            read(into: &output, at: offset, count: count, upTo: end)
            offset += count
        }
        return output
    }
}

// MARK: - Private

private extension PsolaShifter {
    /// Грань вокруг отметки синтеза `mark`: центр анализа — ближайшая к ней точка, кратная периоду от прошлой.
    /// Векторно: кусок входа в рабочий буфер, интерполяция `vDSP_vlint`, окно Ханна из кэша, наложение `vDSP_vadd`.
    func addGrain(at mark: Double) {
        let half = Int(period.rounded())
        var center = mark
        if let lastAnalysis, period != unvoicedPeriod {
            let steps = ((mark - lastAnalysis) / period).rounded()
            center = lastAnalysis + steps * period
        }
        // Не дальше того, что уже записано, и не раньше начала кольца.
        let reach = Double(half) * formantRatio + 2
        center = min(center, Double(written - 1) - reach)
        center = max(center, Double(written - size) + reach)
        lastAnalysis = center
        let length = 2 * half
        // Кусок входа, который читает грань, — подряд в рабочий буфер.
        let first = Int((center - reach).rounded(.down))
        let span = Int(2 * reach) + 2
        if table.count < span {
            table = [Float](repeating: 0, count: span)
        }
        copyInput(from: first, count: span, into: &table)
        if positions.count < length {
            positions = [Float](repeating: 0, count: length)
            grain = [Float](repeating: 0, count: length)
        }
        var start = Float(center - Double(half) * formantRatio - Double(first))
        var step = Float(formantRatio)
        vDSP_vramp(&start, &step, &positions, 1, vDSP_Length(length))
        vDSP_vlint(table, positions, 1, &grain, 1, vDSP_Length(length), vDSP_Length(span))
        let window = hann(half)
        vDSP_vmul(grain, 1, window, 1, &grain, 1, vDSP_Length(length))
        let firstSlot = Int(mark.rounded()) - half
        addToRing(&accumulator, grain, at: firstSlot, count: length)
        addToRing(&weights, window, at: firstSlot, count: length)
    }

    func write(_ samples: [Float], from offset: Int, count: Int) {
        var copied = 0
        while copied < count {
            let slot = (written + copied) % size
            let run = min(count - copied, size - slot)
            input.withUnsafeMutableBufferPointer { target in
                samples.withUnsafeBufferPointer { source in
                    if let to = target.baseAddress, let from = source.baseAddress {
                        (to + slot).update(from: from + offset + copied, count: run)
                    }
                }
            }
            copied += run
        }
        written += count
    }

    /// Выход `count` отсчётов, заканчивая перед `end`: накопленное, делённое на сумму окон; прочитанное — обнулить.
    func read(into output: inout [Float], at offset: Int, count: Int, upTo end: Int) {
        let start = end - count
        for index in 0 ..< count where start + index >= 0 {
            let slot = (start + index) % size
            let weight = weights[slot]
            output[offset + index] = weight > 1e-3 ? accumulator[slot] / weight : 0
            accumulator[slot] = 0
            weights[slot] = 0
        }
    }

    /// Окно Ханна на 2 × `half` отсчётов (кэш на последний период).
    func hann(_ half: Int) -> [Float] {
        if cachedHalf != half {
            cachedHalf = half
            cachedWindow = (0 ..< 2 * half).map { index in
                Float(0.5 - 0.5 * cos(Double.pi * Double(index) / Double(half)))
            }
        }
        return cachedWindow
    }

    func copyInput(from start: Int, count: Int, into destination: inout [Float]) {
        var copied = 0
        while copied < count {
            let slot = ((start + copied) % size + size) % size
            let run = min(count - copied, size - slot)
            destination.withUnsafeMutableBufferPointer { target in
                input.withUnsafeBufferPointer { source in
                    if let to = target.baseAddress, let from = source.baseAddress {
                        (to + copied).update(from: from + slot, count: run)
                    }
                }
            }
            copied += run
        }
    }

    func addToRing(_ ring: inout [Float], _ values: [Float], at start: Int, count: Int) {
        var added = 0
        while added < count {
            let slot = ((start + added) % size + size) % size
            let run = min(count - added, size - slot)
            ring.withUnsafeMutableBufferPointer { target in
                values.withUnsafeBufferPointer { source in
                    if let to = target.baseAddress, let from = source.baseAddress {
                        vDSP_vadd(to + slot, 1, from + added, 1, to + slot, 1, vDSP_Length(run))
                    }
                }
            }
            added += run
        }
    }

    /// Период основного тона по автокорреляции последних ~43 мс, прореженных в 4 раза; nil — тона нет.
    /// Векторно: прореживание — сумма четырёх прореженных копий, корреляция по всем лагам — один `vDSP_conv`.
    func estimatePeriod() -> Double? {
        let decimation = 4
        let count = 512
        guard written >= count * decimation else {
            return nil
        }
        let raw = count * decimation
        if recent.count < raw {
            recent = [Float](repeating: 0, count: raw)
            decimated = [Float](repeating: 0, count: count)
        }
        copyInput(from: written - raw, count: raw, into: &recent)
        recent.withUnsafeBufferPointer { source in
            decimated.withUnsafeMutableBufferPointer { target in
                guard let from = source.baseAddress, let to = target.baseAddress else {
                    return
                }
                vDSP_vadd(from, decimation, from + 1, decimation, to, 1, vDSP_Length(count))
                vDSP_vadd(to, 1, from + 2, decimation, to, 1, vDSP_Length(count))
                vDSP_vadd(to, 1, from + 3, decimation, to, 1, vDSP_Length(count))
            }
        }
        let minLag = max(2, minPeriod / decimation)
        let maxLag = maxPeriod / decimation
        let length = count - maxLag - 1
        let lags = maxLag + 2
        if correlations.count < lags {
            correlations = [Float](repeating: 0, count: lags)
            energies = [Float](repeating: 0, count: lags)
        }
        var energy: Float = 0
        decimated.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return
            }
            vDSP_svesq(base, 1, &energy, vDSP_Length(length))
            // Корреляция окна с самим собой при сдвигах 0…lags−1 и энергия сдвинутых окон.
            vDSP_conv(base, 1, base, 1, &correlations, 1, vDSP_Length(lags), vDSP_Length(length))
            var squares = [Float](repeating: 0, count: count)
            vDSP_vsq(base, 1, &squares, 1, vDSP_Length(count))
            var running: Float = 0
            vDSP_sve(squares, 1, &running, vDSP_Length(length))
            for lag in 0 ..< lags {
                energies[lag] = running
                if lag + length < count {
                    running += squares[lag + length] - squares[lag]
                }
            }
        }
        guard energy > 1e-6 else {
            return nil
        }
        for lag in 0 ..< lags {
            correlations[lag] /= max(1e-9, (energy * energies[lag]).squareRoot())
        }
        return bestLag(minLag: minLag, maxLag: maxLag).map { $0 * Double(decimation) }
    }

    /// Лаг основного тона по нормированной корреляции, с дробной частью; nil — тона нет.
    func bestLag(minLag: Int, maxLag: Int) -> Double? {
        var best = minLag
        for lag in minLag ... maxLag where correlations[lag] > correlations[best] {
            best = lag
        }
        guard correlations[best] > 0.5 else {
            return nil
        }
        // Первый пик выше 0,9 от лучшего — против ошибки октавы (лучший бывает на двойном периоде).
        if let first = (minLag ... best).first(where: { lag in
            correlations[lag] > 0.9 * correlations[best]
                && correlations[lag] >= correlations[lag - 1] && correlations[lag] >= correlations[lag + 1]
        }) {
            best = first
        }
        let left = correlations[best - 1], center = correlations[best], right = correlations[best + 1]
        let denominator = left - 2 * center + right
        let shift = abs(denominator) > 1e-9 ? 0.5 * (left - right) / denominator : 0
        return Double(best) + Double(max(-0.5, min(0.5, shift)))
    }
}

/// Смена голоса по параметрам: высота и форманта (PSOLA) → искажение → кольцевая модуляция → срезы →
/// эхо → зал. Каждая часть работает, только когда её параметр не нулевой. Не потокобезопасен.
public final class VoiceChanger {
    public let sampleRate: Double
    public var parameters = VoiceParameters.neutral
    /// Выключено — звук как есть.
    public var isEnabled = false {
        didSet {
            if isEnabled != oldValue {
                reset()
            }
        }
    }

    private var shifter: PsolaShifter
    private var carrierPhase = 0.0
    private var lowState: Float = 0
    private var highInput: Float = 0
    private var highState: Float = 0
    private var echo: [Float]
    private var echoIndex = 0
    private var reverb: Reverb
    /// Эхо и зал звучали на прошлом куске: выключили — хвосты чистим, чтобы при новом включении не прозвучало старое.
    private var echoActive = false
    private var hallActive = false

    public init(sampleRate: Double = 48000) {
        self.sampleRate = sampleRate
        shifter = PsolaShifter(sampleRate: sampleRate)
        echo = [Float](repeating: 0, count: Int(sampleRate * VoiceParameters.echoDelayRange.upperBound) + 1)
        reverb = Reverb(sampleRate: sampleRate)
    }

    /// Задержка, которую добавляет смена голоса, с (эхо и зал — без задержки прямого звука).
    public var latency: TimeInterval {
        isEnabled && parameters.shiftsPitch ? shifter.latency : 0
    }

    public func process(_ input: [Float]) -> [Float] {
        guard isEnabled else {
            return input
        }
        var samples = input
        if parameters.shiftsPitch {
            shifter.pitchRatio = pow(2, clamp(parameters.pitch, VoiceParameters.pitchRange) / 12)
            shifter.formantRatio = pow(2, clamp(parameters.formant, VoiceParameters.formantRange) / 12)
            samples = shifter.process(samples)
        }
        if parameters.distortion > 0.001 {
            distort(&samples)
        }
        if parameters.ringMix > 0.001 {
            ringModulate(&samples)
        }
        if parameters.lowCut > VoiceParameters.lowCutRange.lowerBound + 1
            || parameters.highCut < VoiceParameters.highCutRange.upperBound - 1 {
            filter(&samples)
        }
        // Параметры читаются на каждом куске: ползунки эха и зала действуют сразу, без пересоздания.
        if parameters.echoMix > 0.001 {
            addEcho(&samples)
            echoActive = true
        } else if echoActive {
            echo = [Float](repeating: 0, count: echo.count)
            echoActive = false
        }
        if parameters.hallMix > 0.001 {
            addHall(&samples)
            hallActive = true
        } else if hallActive {
            reverb = Reverb(sampleRate: sampleRate)
            hallActive = false
        }
        return samples
    }

    public func reset() {
        shifter = PsolaShifter(sampleRate: sampleRate)
        carrierPhase = 0
        lowState = 0
        highInput = 0
        highState = 0
        echo = [Float](repeating: 0, count: echo.count)
        echoIndex = 0
        reverb = Reverb(sampleRate: sampleRate)
        echoActive = false
        hallActive = false
    }
}

// MARK: - Private

private extension VoiceChanger {
    func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Мягкое ограничение tanh: громкость почти та же, тембр жёстче.
    func distort(_ samples: inout [Float]) {
        let drive = Float(1 + 8 * parameters.distortion)
        let makeup = 1 / tanhf(drive * 0.3) * 0.3
        for index in samples.indices {
            samples[index] = tanhf(samples[index] * drive) * makeup
        }
    }

    func ringModulate(_ samples: inout [Float]) {
        let increment = 2 * Double.pi * clamp(parameters.ringFrequency, VoiceParameters.ringFrequencyRange) / sampleRate
        let mix = Float(min(max(parameters.ringMix, 0), 1))
        for index in samples.indices {
            let carrier = Float(sin(carrierPhase))
            samples[index] = samples[index] * (1 - mix) + samples[index] * carrier * mix
            carrierPhase += increment
            if carrierPhase > 2 * .pi {
                carrierPhase -= 2 * .pi
            }
        }
    }

    /// Однополюсные срезы низов (ВЧ-фильтр) и верхов (НЧ-фильтр).
    func filter(_ samples: inout [Float]) {
        let low = Float(exp(-2 * .pi * clamp(parameters.lowCut, VoiceParameters.lowCutRange) / sampleRate))
        let high = Float(1 - exp(-2 * .pi * clamp(parameters.highCut, VoiceParameters.highCutRange) / sampleRate))
        let cutsLow = parameters.lowCut > VoiceParameters.lowCutRange.lowerBound + 1
        let cutsHigh = parameters.highCut < VoiceParameters.highCutRange.upperBound - 1
        for index in samples.indices {
            var value = samples[index]
            if cutsLow {
                let output = low * (highState + value - highInput)
                highInput = value
                highState = output
                value = output
            }
            if cutsHigh {
                lowState += (value - lowState) * high
                value = lowState
            }
            samples[index] = value
        }
    }

    func addEcho(_ samples: inout [Float]) {
        let delay = max(1, min(echo.count - 1, Int(clamp(parameters.echoDelay, VoiceParameters.echoDelayRange) * sampleRate)))
        let feedback = Float(clamp(parameters.echoFeedback, VoiceParameters.echoFeedbackRange))
        let mix = Float(min(max(parameters.echoMix, 0), 1))
        let count = echo.count
        for index in samples.indices {
            let read = (echoIndex - delay + count) % count
            let delayed = echo[read]
            echo[echoIndex] = samples[index] + delayed * feedback
            echoIndex = (echoIndex + 1) % count
            samples[index] += mix * delayed
        }
    }

    func addHall(_ samples: inout [Float]) {
        let mix = Float(min(max(parameters.hallMix, 0), 1))
        reverb.feedback = Float(0.7 + 0.18 * min(max(parameters.hallSize, 0), 1))
        for index in samples.indices {
            samples[index] += mix * reverb.process(samples[index])
        }
    }
}

/// Реверберация Шрёдера: четыре гребёнчатых фильтра параллельно и два всепропускающих последовательно.
/// `feedback` гребёнок — размер зала.
struct Reverb {
    var feedback: Float = 0.78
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
            combs[index][combIndices[index]] = sample + delayed * feedback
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
