import Accelerate
import Foundation
import ZorkoCore

/// Пространственный постфильтр луча для массива Kinect. Delay-and-sum на 22,6 см сбоку глушит слабо: на низких
/// частотах разница фаз между микрофонами мала. Постфильтр смотрит в каждой частотной полосе (кадр 256 при
/// 16 кГц, шаг 128), согласуются ли фазы микрофонов после выравнивания на направление луча. Звук с направления
/// луча складывается в фазе; сбоку фазы расходятся. По расхождению (PHAT) оценивается разброс задержек в
/// сэмплах — он не зависит от частоты, поэтому глушатся и низкие. Маска `exp(−σ²/2s²)` (s — `spread`,
/// меньше — уже) с полом `floor`, сглажена по частоте и по времени (быстро вверх, медленнее вниз) против
/// «музыкального шума». Добавляет задержку в кадр (16 мс). Не потокобезопасен.
///
/// Хвост слова: затухание и мягкие конечные согласные в комнате приходят в основном отражёнными, их фазы
/// расходятся, и маска срезала конец слова на 5–8 dB (разбор записей владельца 21.12). Поэтому после кадра
/// речи из луча (`speechPresence`, громче шума) маска `tailHold` опускается медленнее (`tailRelease`). Пол
/// маски не поднимается: иначе в паузы шло больше шума, и RNNoise после постфильтра сильнее резал начала слов.
public final class SpatialPostFilter {
    public static let frameSize = 256
    public static let hop = 128
    static let log2n = vDSP_Length(8)

    public let geometry: MicArrayGeometry
    public let sampleRate: Double
    /// Направление луча, °.
    public var steering: Double = 0
    /// Допустимый разброс задержек, сэмплы: 1 — узко, 4–5 — широко.
    public var spread: Float = 1
    /// Наименьшее усиление полосы (−20 dB).
    public var floor: Float = 0.1
    /// Сколько держать хвост после кадра речи из луча, с.
    public static let tailHold: TimeInterval = 0.25
    /// Кадр — речь из луча: средняя маска по 250 Гц–4 кГц не меньше этого и кадр громче шума на `presenceMarginDB`.
    public static let speechPresence: Float = 0.6
    public static let presenceMarginDB: Float = 10
    /// Спад маски за кадр (шаг 8 мс): обычно ~3 кадра, в хвосте — медленнее.
    static let release: Float = 0.7
    static let tailRelease: Float = 0.93
    /// Задержка выхода луча относительно входа микрофонов, сэмплов (выравнивание маски и луча).
    public var beamDelay = 0

    /// Задержка, которую добавляет постфильтр, с.
    public var latency: TimeInterval { Double(Self.frameSize) / sampleRate }

    private let channels: Int
    private let setup: FFTSetup
    private let window: [Float]
    // Последние `frameSize + beamDelay` сэмплов каждого микрофона и последние `frameSize` луча.
    private var micHistory: [[Float]]
    private var beamHistory: [Float]
    private var pending = 0
    private var overlap: [Float]
    private var output: [Float]
    private var gains: [Float]
    // Рабочие буферы кадра.
    private var real: [[Float]]
    private var imag: [[Float]]
    private var beamReal: [Float]
    private var beamImag: [Float]
    private var frame: [Float]
    /// cos и sin выравнивания на луч по микрофонам и полосам — пересчитываются, только когда луч повернулся.
    private var rotationFor: Double = .nan
    private var rotationCos: [[Float]] = []
    private var rotationSin: [[Float]] = []
    /// Сколько кадров ещё держать хвост.
    private var holdHops = 0
    /// Оценка шума по энергии кадра луча (медленно вверх, сразу вниз), dB.
    private var noiseFloorDB: Float = 0
    /// 1/ω² по полосам (у постоянной — 0).
    private let inverseOmegaSquared: [Float] = (0 ..< SpatialPostFilter.frameSize / 2).map { bin in
        let omega = 2 * Float.pi * Float(bin) / Float(SpatialPostFilter.frameSize)
        return bin == 0 ? 0 : 1 / (omega * omega)
    }

    public init(geometry: MicArrayGeometry = .kinect, sampleRate: Double = 16000) {
        self.geometry = geometry
        self.sampleRate = sampleRate
        channels = geometry.positions.count
        guard let setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("vDSP_create_fftsetup")
        }
        self.setup = setup
        // Корень из периодического окна Ханна: при шаге в полкадра анализ × синтез складываются в 1.
        window = (0 ..< Self.frameSize).map { Float(sin(Double.pi * Double($0) / Double(Self.frameSize))) }
        micHistory = Array(repeating: [Float](repeating: 0, count: Self.frameSize), count: channels)
        beamHistory = [Float](repeating: 0, count: Self.frameSize)
        overlap = [Float](repeating: 0, count: Self.frameSize)
        output = [Float](repeating: 0, count: Self.frameSize - Self.hop)
        gains = [Float](repeating: 1, count: Self.frameSize / 2)
        real = Array(repeating: [Float](repeating: 0, count: Self.frameSize / 2), count: channels)
        imag = real
        beamReal = [Float](repeating: 0, count: Self.frameSize / 2)
        beamImag = beamReal
        frame = [Float](repeating: 0, count: Self.frameSize)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    /// Кусок микрофонов (каналы чередуются) и луч той же длины → отфильтрованный луч той же длины
    /// (с постоянной задержкой `latency`).
    public func process(_ chunk: AudioChunk, beam: [Float]) -> [Float] {
        let frames = min(chunk.frameCount, beam.count)
        guard chunk.channelCount == channels, frames > 0 else {
            return beam
        }
        var column = [Float](repeating: 0, count: frames)
        for channel in 0 ..< channels {
            chunk.samples.withUnsafeBufferPointer { input in
                guard let base = input.baseAddress else {
                    return
                }
                var zero: Float = 0
                vDSP_vsadd(base + channel, vDSP_Stride(channels), &zero, &column, 1, vDSP_Length(frames))
            }
            micHistory[channel] += column
        }
        beamHistory += beam.prefix(frames)
        pending += frames
        while pending >= Self.hop {
            // Кадр кончается за `pending - hop` сэмплов до конца истории.
            processFrame(fromEnd: pending - Self.hop)
            pending -= Self.hop
        }
        trimHistory()
        let result = Array(output.prefix(frames))
        output.removeFirst(min(frames, output.count))
        return result + [Float](repeating: 0, count: frames - result.count)
    }

    public func reset() {
        for channel in 0 ..< channels {
            micHistory[channel] = [Float](repeating: 0, count: Self.frameSize)
        }
        beamHistory = [Float](repeating: 0, count: Self.frameSize)
        pending = 0
        overlap = [Float](repeating: 0, count: Self.frameSize)
        output = [Float](repeating: 0, count: Self.frameSize - Self.hop)
        gains = [Float](repeating: 1, count: Self.frameSize / 2)
        holdHops = 0
        noiseFloorDB = 0
    }
}

// MARK: - Private

private extension SpatialPostFilter {
    /// Кадр кончается за `fromEnd` сэмплов до конца истории; кадр микрофонов — ещё на `beamDelay` раньше
    /// (луч отстаёт от входа). Истории обрезаются по-разному, поэтому индексы — от конца каждой.
    func processFrame(fromEnd: Int) {
        let half = Self.frameSize / 2
        for channel in 0 ..< channels {
            let micEnd = micHistory[channel].count - fromEnd - beamDelay
            let start = micEnd - Self.frameSize
            if start >= 0 {
                analyze(micHistory[channel][start ..< micEnd], real: &real[channel], imag: &imag[channel])
            }
        }
        let beamEnd = beamHistory.count - fromEnd
        analyze(beamHistory[(beamEnd - Self.frameSize) ..< beamEnd], real: &beamReal, imag: &beamImag)
        updateRotation()
        let raw = mask()
        let holding = updateHold(raw)
        let release = holding ? Self.tailRelease : Self.release
        // Сглаживание по частоте (3 полосы) и по времени: вверх сразу, вниз за ~3 кадра (в хвосте слова — медленнее).
        for bin in 1 ..< half {
            let smoothed = (raw[max(bin - 1, 1)] + raw[bin] + raw[min(bin + 1, half - 1)]) / 3
            gains[bin] = max(smoothed, gains[bin] * release, floor)
        }
        // Постоянная и Найквист (в упакованном виде — элемент 0) — по соседним полосам.
        gains[0] = gains[1]
        // Маска на луч, обратно во время, окно синтеза, сложение с перекрытием.
        beamReal[0] *= gains[1]
        beamImag[0] *= gains[half - 1]
        // Элемент 0 (постоянная и Найквист) уже домножен выше: сохраняем его и возвращаем после умножения.
        let dc = beamReal[0], nyquist = beamImag[0]
        vDSP_vmul(beamReal, 1, gains, 1, &beamReal, 1, vDSP_Length(half))
        vDSP_vmul(beamImag, 1, gains, 1, &beamImag, 1, vDSP_Length(half))
        beamReal[0] = dc
        beamImag[0] = nyquist
        synthesize()
        vDSP_vadd(overlap, 1, frame, 1, &overlap, 1, vDSP_Length(Self.frameSize))
        output += overlap.prefix(Self.hop)
        overlap.removeFirst(Self.hop)
        overlap += [Float](repeating: 0, count: Self.hop)
    }

    /// Маска по полосам (элемент 0 не используется): выравнивание на луч, единичные векторы (PHAT), их среднее
    /// → согласованность C; |среднее e^{jφ}|² = e^{−σφ²} → разброс задержек σ² = −ln C / ω² (сэмплы²);
    /// маска exp(−σ²/2s²) не ниже пола. Всё векторами vDSP/vForce: в отладочной сборке цикл стоил 3 % ядра.
    func mask() -> [Float] {
        let half = Self.frameSize / 2
        let length = vDSP_Length(half)
        var sumReal = [Float](repeating: 0, count: half), sumImag = [Float](repeating: 0, count: half)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var magnitude = [Float](repeating: 0, count: half)
        var tiny: Float = 1e-20
        for channel in 0 ..< channels {
            // (a + jb)(c + js) = (ac − bs) + j(as + bc)
            vDSP_vmmsb(real[channel], 1, rotationCos[channel], 1, imag[channel], 1, rotationSin[channel], 1, &re, 1, length)
            vDSP_vmma(real[channel], 1, rotationSin[channel], 1, imag[channel], 1, rotationCos[channel], 1, &im, 1, length)
            vDSP_vdist(re, 1, im, 1, &magnitude, 1, length)
            vDSP_vthr(magnitude, 1, &tiny, &magnitude, 1, length)
            vDSP_vdiv(magnitude, 1, re, 1, &re, 1, length)
            vDSP_vdiv(magnitude, 1, im, 1, &im, 1, length)
            vDSP_vadd(sumReal, 1, re, 1, &sumReal, 1, length)
            vDSP_vadd(sumImag, 1, im, 1, &sumImag, 1, length)
        }
        var coherence = [Float](repeating: 0, count: half)
        vDSP_vdist(sumReal, 1, sumImag, 1, &coherence, 1, length)
        var scale = 1 / Float(channels)
        vDSP_vsmul(coherence, 1, &scale, &coherence, 1, length)
        vDSP_vsq(coherence, 1, &coherence, 1, length)
        var smallest: Float = 1e-6
        vDSP_vthr(coherence, 1, &smallest, &coherence, 1, length)
        var count = Int32(half)
        var logs = [Float](repeating: 0, count: half)
        vvlogf(&logs, coherence, &count)
        // −ln C / ω² · (−1 / 2s²) = ln C / (2 s² ω²)
        var exponent = [Float](repeating: 0, count: half)
        vDSP_vmul(logs, 1, inverseOmegaSquared, 1, &exponent, 1, length)
        var factor = 1 / (2 * spread * spread)
        vDSP_vsmul(exponent, 1, &factor, &exponent, 1, length)
        var result = [Float](repeating: 0, count: half)
        vvexpf(&result, exponent, &count)
        var low = floor
        vDSP_vthr(result, 1, &low, &result, 1, length)
        return result
    }

    /// Речь из луча в этом кадре — продлить удержание хвоста; true — хвост держится.
    func updateHold(_ raw: [Float]) -> Bool {
        let bins = Self.presenceBins(sampleRate: sampleRate)
        let presence = raw[bins].reduce(0, +) / Float(bins.count)
        var energy: Float = 0
        vDSP_svesq(beamReal, 1, &energy, vDSP_Length(Self.frameSize / 2))
        var imagEnergy: Float = 0
        vDSP_svesq(beamImag, 1, &imagEnergy, vDSP_Length(Self.frameSize / 2))
        let energyDB = 10 * log10f(max(energy + imagEnergy, 1e-20))
        // Шум: вниз сразу, вверх на 1 dB в секунду (речь его не поднимает).
        let rise = Float(Double(Self.hop) / sampleRate)
        noiseFloorDB = noiseFloorDB == 0 ? energyDB : min(energyDB, noiseFloorDB + rise)
        if presence >= Self.speechPresence, energyDB > noiseFloorDB + Self.presenceMarginDB {
            holdHops = Int((Self.tailHold * sampleRate / Double(Self.hop)).rounded())
        } else if holdHops > 0 {
            holdHops -= 1
        }
        return holdHops > 0
    }

    /// Полосы речи 250 Гц–4 кГц.
    static func presenceBins(sampleRate: Double) -> Range<Int> {
        let width = sampleRate / Double(frameSize)
        let low = max(Int((250 / width).rounded()), 1)
        let high = min(Int((4000 / width).rounded()), frameSize / 2)
        return low ..< max(high, low + 1)
    }

    func updateRotation() {
        guard abs(steering - rotationFor) > 0.01 || rotationCos.isEmpty else {
            return
        }
        rotationFor = steering
        let half = Self.frameSize / 2
        rotationCos = []
        rotationSin = []
        for channel in 0 ..< channels {
            let delay = geometry.arrivalDelay(index: channel, degrees: steering, sampleRate: sampleRate)
            let phases = (0 ..< half).map { 2 * Double.pi * Double($0) / Double(Self.frameSize) * delay }
            rotationCos.append(phases.map { Float(cos($0)) })
            rotationSin.append(phases.map { Float(sin($0)) })
        }
    }

    func analyze(_ samples: ArraySlice<Float>, real: inout [Float], imag: inout [Float]) {
        let windowed = vDSP.multiply(Array(samples), window)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imag.withUnsafeMutableBufferPointer { imagBuffer in
                guard let realBase = realBuffer.baseAddress, let imagBase = imagBuffer.baseAddress else {
                    return
                }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: Self.frameSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.frameSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
            }
        }
    }

    /// Обратное БПФ луча в `frame` с окном синтеза (масштаб vDSP: прямое ×2, обратное ×N).
    func synthesize() {
        beamReal.withUnsafeMutableBufferPointer { realBuffer in
            beamImag.withUnsafeMutableBufferPointer { imagBuffer in
                guard let realBase = realBuffer.baseAddress, let imagBase = imagBuffer.baseAddress else {
                    return
                }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_INVERSE))
                frame.withUnsafeMutableBufferPointer { output in
                    output.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: Self.frameSize / 2) {
                        vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(Self.frameSize / 2))
                    }
                }
            }
        }
        var scale = 1 / Float(2 * Self.frameSize)
        vDSP_vsmul(frame, 1, &scale, &frame, 1, vDSP_Length(Self.frameSize))
        vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(Self.frameSize))
    }

    /// Держим историю: кадр плюс задержка луча плюс ещё не обработанное.
    func trimHistory() {
        let keepBeam = Self.frameSize + pending
        if beamHistory.count > keepBeam * 2 {
            beamHistory.removeFirst(beamHistory.count - keepBeam)
        }
        let keepMic = keepBeam + beamDelay
        for channel in 0 ..< channels where micHistory[channel].count > keepMic * 2 {
            micHistory[channel].removeFirst(micHistory[channel].count - keepMic)
        }
    }
}
