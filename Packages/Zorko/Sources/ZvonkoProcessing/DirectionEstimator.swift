import Accelerate
import Foundation
import ZorkoCore

/// Направление на источник звука по массиву микрофонов (GCC-PHAT): для пар микрофонов взаимная корреляция
/// с нормировкой фазы, пик даёт разницу времени прихода (дробную — параболой по трём точкам), из неё — угол.
/// Углы пар усредняются с весом уверенности. Окно 1024 сэмпла (64 мс при 16 кГц), шаг 512.
/// Не потокобезопасен: живёт на потоке конвейера.
public final class DirectionEstimator {
    public static let frameSize = 1024
    public static let hop = 512
    static let fftLog2 = 11
    static let fftSize = 1 << fftLog2

    public let geometry: MicArrayGeometry
    public let sampleRate: Double
    /// Пары микрофонов: крайние (самая точная) и две пары с одним крайним.
    let pairs: [(Int, Int)] = [(0, 3), (0, 2), (1, 3)]

    private let setup: FFTSetup
    private var buffers: [[Float]]
    private let window: [Float]
    private var spectraReal: [[Float]]
    private var spectraImag: [[Float]]
    private var magnitudes = [Float](repeating: 0, count: DirectionEstimator.fftSize / 2)
    private var crossReal = [Float](repeating: 0, count: DirectionEstimator.fftSize / 2)
    private var crossImag = [Float](repeating: 0, count: DirectionEstimator.fftSize / 2)
    private var correlation = [Float](repeating: 0, count: DirectionEstimator.fftSize)
    /// Пик PHAT для полностью совпадающих сигналов — для уверенности 0…1.
    private var fullPeak: Float = 1

    public private(set) var latest: SoundDirection?

    public init(geometry: MicArrayGeometry = .kinect, sampleRate: Double = 16000) {
        self.geometry = geometry
        self.sampleRate = sampleRate
        setup = vDSP_create_fftsetup(vDSP_Length(Self.fftLog2), FFTRadix(kFFTRadix2))! // swiftlint:disable:this force_unwrapping
        let channels = geometry.positions.count
        buffers = Array(repeating: [], count: channels)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Self.frameSize, isHalfWindow: false)
        spectraReal = Array(repeating: [Float](repeating: 0, count: Self.fftSize / 2), count: channels)
        spectraImag = Array(repeating: [Float](repeating: 0, count: Self.fftSize / 2), count: channels)
        fullPeak = computeFullPeak()
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    /// Добавить кусок (каналы чередуются, их столько же, сколько микрофонов). Возвращает новую оценку,
    /// если набралось окно, иначе nil.
    @discardableResult
    public func process(_ chunk: AudioChunk) -> SoundDirection? {
        let channels = geometry.positions.count
        guard chunk.channelCount == channels else {
            return nil
        }
        let frames = chunk.frameCount
        var channelSamples = [Float](repeating: 0, count: frames)
        for channel in 0 ..< channels {
            chunk.samples.withUnsafeBufferPointer { input in
                if let base = input.baseAddress {
                    var zero: Float = 0
                    vDSP_vsadd(base + channel, vDSP_Stride(channels), &zero, &channelSamples, 1, vDSP_Length(frames))
                }
            }
            buffers[channel] += channelSamples
        }
        var result: SoundDirection?
        while buffers[0].count >= Self.frameSize {
            result = estimate()
            for channel in 0 ..< channels {
                buffers[channel].removeFirst(Self.hop)
            }
        }
        if let result {
            latest = result
        }
        return result
    }

    public func reset() {
        for channel in buffers.indices {
            buffers[channel].removeAll()
        }
        latest = nil
    }
}

// MARK: - Private

private extension DirectionEstimator {
    func estimate() -> SoundDirection? {
        for channel in buffers.indices {
            spectrum(of: Array(buffers[channel].prefix(Self.frameSize)), channel: channel)
        }
        var weightedSum = 0.0
        var weights = 0.0
        var bestConfidence = 0.0
        for (a, b) in pairs {
            guard let (lag, confidence) = pairLag(a, b) else {
                continue
            }
            let distance = geometry.positions[b] - geometry.positions[a]
            // Пик корреляции — t_b − t_a; sin θ = −c·lag / (fs·(x_b − x_a)).
            let sine = -MicArrayGeometry.speedOfSound * lag / (sampleRate * distance)
            let degrees = asin(min(max(sine, -1), 1)) * 180 / .pi
            let weight = confidence * abs(distance)
            weightedSum += degrees * weight
            weights += weight
            bestConfidence = max(bestConfidence, confidence)
        }
        guard weights > 0 else {
            return nil
        }
        return SoundDirection(degrees: weightedSum / weights, confidence: bestConfidence)
    }

    /// Окно Ханна, дополнение нулями до `fftSize`, прямое БПФ в упакованный вид.
    func spectrum(of samples: [Float], channel: Int) {
        var padded = [Float](repeating: 0, count: Self.fftSize)
        vDSP_vmul(samples, 1, window, 1, &padded, 1, vDSP_Length(Self.frameSize))
        spectraReal[channel].withUnsafeMutableBufferPointer { real in
            spectraImag[channel].withUnsafeMutableBufferPointer { imag in
                guard let realBase = real.baseAddress, let imagBase = imag.baseAddress else {
                    return
                }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                padded.withUnsafeBufferPointer { input in
                    input.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(Self.fftLog2), FFTDirection(FFT_FORWARD))
            }
        }
    }

    /// GCC-PHAT пары: дробная задержка (t_b − t_a, сэмплов) и уверенность 0…1.
    func pairLag(_ a: Int, _ b: Int) -> (Double, Double)? {
        let half = Self.fftSize / 2
        // conj(A)·B, нормировка по модулю (PHAT). DC и Найквиста (в упакованном виде — элемент 0) не берём.
        phat(a, b, count: half)
        inverse()
        let maxLag = Int(geometry.maxLag(a, b, sampleRate: sampleRate).rounded(.up)) + 1
        var bestLag = 0
        var bestValue = -Float.infinity
        for lag in -maxLag ... maxLag {
            let value = correlation[(lag + Self.fftSize) % Self.fftSize]
            if value > bestValue {
                bestValue = value
                bestLag = lag
            }
        }
        guard bestValue > 0 else {
            return nil
        }
        // Парабола по соседям — дробная часть задержки.
        let left = correlation[(bestLag - 1 + Self.fftSize) % Self.fftSize]
        let right = correlation[(bestLag + 1 + Self.fftSize) % Self.fftSize]
        let denominator = left - 2 * bestValue + right
        let shift = abs(denominator) > 1e-12 ? 0.5 * (left - right) / denominator : 0
        let lag = Double(bestLag) + Double(max(-0.5, min(0.5, shift)))
        return (lag, Double(min(1, bestValue / fullPeak)))
    }

    /// `cross` = conj(A)·B / |conj(A)·B|; бины почти без энергии — нули.
    func phat(_ a: Int, _ b: Int, count: Int) {
        let length = vDSP_Length(count)
        crossReal.withUnsafeMutableBufferPointer { real in
            crossImag.withUnsafeMutableBufferPointer { imag in
                guard let cr = real.baseAddress, let ci = imag.baseAddress else {
                    return
                }
                var cross = DSPSplitComplex(realp: cr, imagp: ci)
                // Спектры только читаем: вложенный изменяемый доступ к двум элементам одного массива — конфликт.
                let first = spectraReal[a], firstImag = spectraImag[a]
                let second = spectraReal[b], secondImag = spectraImag[b]
                first.withUnsafeBufferPointer { ar in
                    firstImag.withUnsafeBufferPointer { ai in
                        second.withUnsafeBufferPointer { br in
                            secondImag.withUnsafeBufferPointer { bi in
                                guard let arBase = ar.baseAddress, let aiBase = ai.baseAddress,
                                      let brBase = br.baseAddress, let biBase = bi.baseAddress
                                else {
                                    return
                                }
                                var aSplit = DSPSplitComplex(realp: UnsafeMutablePointer(mutating: arBase),
                                                             imagp: UnsafeMutablePointer(mutating: aiBase))
                                var bSplit = DSPSplitComplex(realp: UnsafeMutablePointer(mutating: brBase),
                                                             imagp: UnsafeMutablePointer(mutating: biBase))
                                // −1: первый множитель сопряжённый.
                                vDSP_zvmul(&aSplit, 1, &bSplit, 1, &cross, 1, length, -1)
                            }
                        }
                    }
                }
                vDSP_zvabs(&cross, 1, &magnitudes, 1, length)
                var floor: Float = 1e-12
                vDSP_vthr(magnitudes, 1, &floor, &magnitudes, 1, length)
                vDSP_vdiv(magnitudes, 1, cr, 1, cr, 1, length)
                vDSP_vdiv(magnitudes, 1, ci, 1, ci, 1, length)
            }
        }
        // DC и Найквист (в упакованном виде — элемент 0) не берём.
        crossReal[0] = 0
        crossImag[0] = 0
    }

    /// Обратное БПФ `cross*` в `correlation` (реальный сигнал, лаг 0 — индекс 0, отрицательные — с конца).
    func inverse() {
        crossReal.withUnsafeMutableBufferPointer { real in
            crossImag.withUnsafeMutableBufferPointer { imag in
                guard let realBase = real.baseAddress, let imagBase = imag.baseAddress else {
                    return
                }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(Self.fftLog2), FFTDirection(FFT_INVERSE))
                correlation.withUnsafeMutableBufferPointer { output in
                    output.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) {
                        vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(Self.fftSize / 2))
                    }
                }
            }
        }
    }

    /// Пик PHAT, если сигналы совпадают полностью (все бины с единичным модулем и нулевой фазой).
    func computeFullPeak() -> Float {
        crossReal = [Float](repeating: 1, count: Self.fftSize / 2)
        crossImag = [Float](repeating: 0, count: Self.fftSize / 2)
        crossReal[0] = 0
        inverse()
        return max(correlation[0], 1e-6)
    }
}
