import Accelerate
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Смена голоса (шаг 8): высота, «Робот», «Эхо и зал», задержка, громкость для картинки до смены голоса.
@Suite struct VoiceChangerTests {
    static let rate = 48000.0

    func sine(_ frequency: Double, seconds: Double = 1) -> [Float] {
        SyntheticAudio.sine(frequency: frequency, amplitude: 0.5, duration: seconds, sampleRate: Self.rate).samples
    }

    /// Кусками по 10 мс, как в конвейере.
    func run(_ changer: VoiceChanger, _ input: [Float]) -> [Float] {
        stride(from: 0, to: input.count, by: 480).flatMap { changer.process(Array(input[$0 ..< min($0 + 480, input.count)])) }
    }

    /// Амплитудный спектр последних 8192 сэмплов (окно Ханна); шаг частоты rate / 8192.
    func spectrum(_ samples: [Float]) -> [Float] {
        let n = 8192
        let tail = Array(samples.suffix(n))
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let windowed = vDSP.multiply(tail, window)
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var magnitudes = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imag.withUnsafeMutableBufferPointer { imagBuffer in
                guard let realBase = realBuffer.baseAddress, let imagBase = imagBuffer.baseAddress,
                      let setup = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))
                else {
                    return
                }
                defer { vDSP_destroy_fftsetup(setup) }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, 13, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }
        magnitudes[0] = 0
        return magnitudes
    }

    /// Центр масс спектра в полосе ±25% вокруг `frequency`. Сдвиг высоты окнами даёт боковые полосы вокруг
    /// новой частоты (модуляция сменой головок), центр у них — сама частота.
    func centroid(near frequency: Double, in samples: [Float]) -> Double {
        let magnitudes = spectrum(samples)
        let low = Int(frequency * 0.75 * 8192 / Self.rate), high = Int(frequency * 1.25 * 8192 / Self.rate)
        var weighted = 0.0, total = 0.0
        for index in low ... high {
            let power = Double(magnitudes[index] * magnitudes[index])
            weighted += power * Double(index) * Self.rate / 8192
            total += power
        }
        return total > 0 ? weighted / total : 0
    }

    func magnitude(at frequency: Double, in samples: [Float]) -> Float {
        let magnitudes = spectrum(samples)
        let index = Int((frequency * 8192 / Self.rate).rounded())
        return magnitudes[max(0, index - 2) ... min(magnitudes.count - 1, index + 2)].max() ?? 0
    }

    /// Сдвиг высоты меняет основную частоту на нужный интервал.
    @Test(arguments: [12.0, -12, 5, -7])
    func pitchShiftsFrequency(semitones: Double) {
        let changer = VoiceChanger(sampleRate: Self.rate)
        changer.effect = .pitch
        changer.semitones = semitones
        let out = run(changer, sine(440))
        let expected = 440 * pow(2, semitones / 12)
        let measured = centroid(near: expected, in: out)
        #expect(abs(measured - expected) / expected < 0.03, "ждали \(expected), получили \(measured)")
        // Исходной частоты почти не осталось.
        #expect(magnitude(at: 440, in: out) < magnitude(at: expected, in: out) / 4)
    }

    /// «Робот»: кольцевая модуляция даёт боковые частоты f ± 70 Гц, а сама частота почти пропадает.
    @Test func robotMakesSidebands() {
        let changer = VoiceChanger(sampleRate: Self.rate)
        changer.effect = .robot
        let out = run(changer, sine(1000))
        let lower = magnitude(at: 1000 - VoiceChanger.robotCarrier, in: out)
        let upper = magnitude(at: 1000 + VoiceChanger.robotCarrier, in: out)
        let carrier = magnitude(at: 1000, in: out)
        #expect(lower > carrier * 3 && upper > carrier * 3, "\(lower) \(upper) против \(carrier)")
    }

    /// «Эхо и зал»: после конца звука ещё слышно отражения.
    @Test func hallLeavesTail() {
        let changer = VoiceChanger(sampleRate: Self.rate)
        changer.effect = .hall
        let out = run(changer, sine(440, seconds: 0.3) + [Float](repeating: 0, count: 24000))
        let tail = Array(out[(14400 + 4800) ..< (14400 + 14400)])
        #expect(AudioLevelMeter.measure(tail).rmsDB > -40)
    }

    /// Задержка любой смены голоса — в бюджете 50 мс вместе с остальной обработкой не больше 30 мс своей.
    @Test func latencyWithinBudget() {
        let changer = VoiceChanger(sampleRate: Self.rate)
        for effect in VoiceEffect.allCases {
            changer.effect = effect
            #expect(changer.latency <= 0.03)
        }
    }

    /// Громкость для картинки считается до смены голоса: «Робот» её не меняет.
    @Test func privacyLevelIsBeforeVoiceChange() {
        func outputLevel(_ effect: VoiceEffect) -> AudioLevel {
            var settings = AudioProcessingSettings.off
            settings.voiceEffect = effect
            let pipeline = AudioPipeline(settings: settings)
            var levels = AudioLevels.silence
            for index in 0 ..< 50 {
                levels = pipeline.processLevels(SyntheticAudio.sine(amplitude: 0.3, startFrame: index * 960))
            }
            return levels.output
        }
        #expect(outputLevel(.robot) == outputLevel(.off))
    }

    /// Выключено — звук без изменений.
    @Test func offPassesThrough() {
        let changer = VoiceChanger(sampleRate: Self.rate)
        let input = sine(440, seconds: 0.1)
        #expect(run(changer, input) == input)
    }
}
