import Accelerate
import Foundation
import ZorkoCore

/// Режекция сетевого гула для дальнего микрофона. У Kinect в паузах виден ряд гармоник сети (на записи владельца
/// 100–400 Гц, до +26 dB над шумом микрофона): ФВЧ снимает только основную, а нормализатор и автоусиление
/// поднимают остальные до звонка.
///
/// Частота сети определяется сама по паузам (`process(_:isPause:)`): копим 0,2 с тишины (разрешение 5 Гц),
/// по Гёрцелю сравниваем гармоники 50 и 60 Гц с фоном рядом. Гармоники выше фона на `detectionMarginDB` —
/// включается гребёнка режекторов (8 гармоник, добротность 40: полоса 1,25 Гц на 50 Гц и 10 Гц на 400 Гц,
/// речь почти не задевает). Гула нет — звук не трогается. IIR, задержки нет. Не потокобезопасен.
public final class HumNotch {
    public static let harmonics = 8
    public static let quality = 40.0
    /// Гармоники над фоном на столько — гул есть.
    public static let detectionMarginDB: Float = 6
    /// Сколько пауз копить на одно решение, с.
    public static let windowDuration: TimeInterval = 0.2
    /// Решений подряд, чтобы сменить частоту (без дребезга).
    static let confirmations = 2

    public let sampleRate: Double
    /// Найденная частота сети; nil — гула нет (или ещё не набралось пауз).
    public private(set) var mains: Double?

    private var window: [Float] = []
    private var candidate: Double??
    private var candidateCount = 0
    private var setup: vDSP_biquad_Setup?
    private var delays: [Float] = []

    public init(sampleRate: Double = AudioSinkFormat.sampleRate) {
        self.sampleRate = sampleRate
    }

    deinit {
        if let setup {
            vDSP_biquad_DestroySetup(setup)
        }
    }

    /// `isPause` — шумоподавление не слышит речи: такие куски идут на определение частоты.
    public func process(_ samples: [Float], isPause: Bool) -> [Float] {
        if isPause {
            window += samples
            let needed = Int(Self.windowDuration * sampleRate)
            if window.count >= needed {
                decide(Self.detect(Array(window.prefix(needed)), sampleRate: sampleRate))
                window.removeAll(keepingCapacity: true)
            }
        }
        guard let setup, !samples.isEmpty else {
            return samples
        }
        var output = [Float](repeating: 0, count: samples.count)
        vDSP_biquad(setup, &delays, samples, 1, &output, 1, vDSP_Length(samples.count))
        return output
    }

    public func reset() {
        window.removeAll()
        candidate = nil
        candidateCount = 0
        configure(nil)
    }

    /// Частота сети в куске тишины: 50, 60 или nil (гармоники 2–8 не выше фона ±15 Гц на `detectionMarginDB`).
    /// Спектр — одно БПФ на 16384 точки (окно Ханна, шаг 2,9 Гц при 48 кГц).
    public static func detect(_ samples: [Float], sampleRate: Double) -> Double? {
        let power = spectrum(samples)
        let binWidth = sampleRate / Double(fftSize)
        func at(_ frequency: Double) -> Float {
            let bin = Int((frequency / binWidth).rounded())
            guard bin > 1, bin + 1 < power.count else {
                return 0
            }
            return max(power[bin - 1], power[bin], power[bin + 1])
        }
        func excess(_ base: Double) -> Float {
            var tones: Float = 0, background: Float = 0
            for harmonic in 2 ... 8 {
                let frequency = base * Double(harmonic)
                tones += at(frequency)
                background += (at(frequency - 15) + at(frequency + 15)) / 2
            }
            return 10 * log10f(max(tones, 1e-30) / max(background, 1e-30))
        }
        let fifty = excess(50), sixty = excess(60)
        guard max(fifty, sixty) >= detectionMarginDB else {
            return nil
        }
        return fifty >= sixty ? 50 : 60
    }

    /// Мощность на частоте (Гёрцель, окно Ханна) — для проверок.
    static func goertzelPower(_ samples: [Float], frequency: Double, sampleRate: Double) -> Float {
        let count = samples.count
        let coefficient = 2 * cos(2 * Double.pi * frequency / sampleRate)
        var previous = 0.0, beforePrevious = 0.0
        for index in 0 ..< count {
            let window = 0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(count - 1))
            let value = Double(samples[index]) * window + coefficient * previous - beforePrevious
            beforePrevious = previous
            previous = value
        }
        return Float(previous * previous + beforePrevious * beforePrevious - coefficient * previous * beforePrevious)
    }

    static let fftLog2 = vDSP_Length(14)
    static let fftSize = 1 << 14

    /// Спектр мощности куска (дополняется нулями до `fftSize`).
    static func spectrum(_ samples: [Float]) -> [Float] {
        let count = min(samples.count, fftSize)
        var padded = [Float](repeating: 0, count: fftSize)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: count, isHalfWindow: false)
        vDSP_vmul(samples, 1, window, 1, &padded, 1, vDSP_Length(count))
        var real = [Float](repeating: 0, count: fftSize / 2)
        var imag = [Float](repeating: 0, count: fftSize / 2)
        var power = [Float](repeating: 0, count: fftSize / 2)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imag.withUnsafeMutableBufferPointer { imagBuffer in
                guard let realBase = realBuffer.baseAddress, let imagBase = imagBuffer.baseAddress,
                      let setup = vDSP_create_fftsetup(fftLog2, FFTRadix(kFFTRadix2))
                else {
                    return
                }
                defer { vDSP_destroy_fftsetup(setup) }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                padded.withUnsafeBufferPointer { input in
                    input.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, fftLog2, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(fftSize / 2))
            }
        }
        return power
    }
}

// MARK: - Private

private extension HumNotch {
    /// Новое решение: частота меняется после `confirmations` одинаковых подряд.
    func decide(_ detected: Double?) {
        if candidate.map({ $0 == detected }) == true {
            candidateCount += 1
        } else {
            candidate = .some(detected)
            candidateCount = 1
        }
        if candidateCount >= Self.confirmations, detected != mains {
            configure(detected)
        }
    }

    func configure(_ base: Double?) {
        if let setup {
            vDSP_biquad_DestroySetup(setup)
        }
        setup = nil
        mains = base
        guard let base else {
            return
        }
        var coefficients: [Double] = []
        for harmonic in 1 ... Self.harmonics {
            let frequency = base * Double(harmonic)
            guard frequency < sampleRate / 2 else {
                break
            }
            let w0 = 2 * Double.pi * frequency / sampleRate
            let alpha = sin(w0) / (2 * Self.quality)
            let cosine = cos(w0)
            let a0 = 1 + alpha
            coefficients += [1 / a0, -2 * cosine / a0, 1 / a0, -2 * cosine / a0, (1 - alpha) / a0]
        }
        let sections = coefficients.count / 5
        setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(sections))
        delays = [Float](repeating: 0, count: 2 * sections + 2)
    }
}
