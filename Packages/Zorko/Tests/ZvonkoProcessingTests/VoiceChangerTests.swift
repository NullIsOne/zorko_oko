import Accelerate
import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Смена голоса (шаг 8): высота и форманта, встроенные пресеты, задержка, громкость для картинки до смены голоса.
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

    /// Пила (как голос — богата гармониками) с основной частотой `frequency`.
    func saw(_ frequency: Double, seconds: Double = 2) -> [Float] {
        (0 ..< Int(seconds * Self.rate)).map { index in
            let phase = (Double(index) * frequency / Self.rate).truncatingRemainder(dividingBy: 1)
            return Float(0.3 * (2 * phase - 1))
        }
    }

    func changer(_ configure: (inout VoiceParameters) -> Void) -> VoiceChanger {
        let changer = VoiceChanger(sampleRate: Self.rate)
        changer.isEnabled = true
        configure(&changer.parameters)
        return changer
    }

    /// Сдвиг высоты на весь диапазон, включая края ±12: основной тон на нужном интервале и уровень не пропадает
    /// (прежний сдвиг двумя головками на ±12 гасил сам себя).
    @Test(arguments: [-12.0, -7, -1, 5, 11, 12])
    func pitchShiftsFrequency(semitones: Double) {
        let out = run(changer { $0.pitch = semitones }, saw(220))
        let expected = 220 * pow(2, semitones / 12)
        let measured = centroid(near: expected, in: out)
        #expect(abs(measured - expected) / expected < 0.02, "ждали \(expected), получили \(measured)")
        let level = AudioLevelMeter.measure(Array(out.suffix(48000))).rmsDB
        #expect(level > -26, "уровень \(level) dB")
    }

    /// Форманта отдельно от высоты: основной тон тот же.
    @Test func formantKeepsPitch() {
        let out = run(changer { $0.formant = 4 }, saw(220))
        #expect(abs(centroid(near: 220, in: out) - 220) < 3)
    }

    /// «Пискля» — выше: основной тон поднимается на 5 полутонов.
    @Test func squeakyIsHigher() {
        let out = run(changer { $0 = VoicePreset.squeaky.parameters }, saw(200))
        let expected = 200 * pow(2, VoicePreset.squeaky.parameters.pitch / 12)
        #expect(VoicePreset.squeaky.parameters.pitch > 0 && VoicePreset.squeaky.parameters.formant > 0)
        #expect(abs(centroid(near: expected, in: out) - expected) / expected < 0.02)
    }

    /// Встроенные пресеты — это параметры: «Робот» даёт боковые частоты кольцевой модуляции.
    @Test func robotPresetMakesSidebands() {
        let out = run(changer { $0 = VoicePreset.robot.parameters }, sine(1000))
        let carrier = VoicePreset.robot.parameters.ringFrequency
        let lower = magnitude(at: 1000 - carrier, in: out)
        let upper = magnitude(at: 1000 + carrier, in: out)
        #expect(lower > magnitude(at: 1000, in: out) * 3 && upper > magnitude(at: 1000, in: out) * 3)
    }

    /// «Эхо и зал»: после конца звука ещё слышно отражения.
    @Test func hallPresetLeavesTail() {
        let out = run(changer { $0 = VoicePreset.echoHall.parameters }, sine(440, seconds: 0.3) + [Float](repeating: 0, count: 24000))
        let tail = Array(out[(14400 + 4800) ..< (14400 + 14400)])
        #expect(AudioLevelMeter.measure(tail).rmsDB > -40)
    }

    /// Встроенные пресеты различаются и заданы своими параметрами.
    @Test func builtInPresets() {
        let names = VoicePreset.builtIns.map(\.name)
        #expect(names == ["Робот", "Эхо и зал", "Аноним", "Пискля"])
        #expect(VoicePreset.anonymous.parameters.pitch < 0 && VoicePreset.anonymous.parameters.formant < 0)
        #expect(VoicePreset.builtIns.allSatisfy { $0.isBuiltIn })
    }

    /// Задержка смены голоса: окно PSOLA держит 2,6 периода самого низкого голоса (80 Гц) — не больше 35 мс.
    @Test func latencyWithinBudget() {
        let changer = changer { $0.pitch = 12; $0.formant = 8 }
        #expect(changer.latency <= 0.035)
    }

    /// Громкость для картинки считается до смены голоса: «Робот» её не меняет.
    @Test func privacyLevelIsBeforeVoiceChange() {
        func outputLevel(_ preset: VoicePreset?) -> AudioLevel {
            var settings = AudioProcessingSettings.off
            if let preset {
                settings.apply(preset)
            }
            let pipeline = AudioPipeline(settings: settings)
            var levels = AudioLevels.silence
            for index in 0 ..< 50 {
                levels = pipeline.processLevels(SyntheticAudio.sine(amplitude: 0.3, startFrame: index * 960))
            }
            return levels.output
        }
        #expect(outputLevel(.robot) == outputLevel(nil))
    }

    /// Ползунки эха и зала действуют на следующем куске, без пересоздания; выключили и включили — старого хвоста нет.
    @Test func echoAndHallApplyImmediately() {
        let changer = changer { $0.echoMix = 0.6; $0.echoDelay = 0.05; $0.echoFeedback = 0.5 }
        let silence = [Float](repeating: 0, count: 4800)
        _ = run(changer, sine(440, seconds: 0.2))
        // Сразу после звука эхо слышно.
        #expect(AudioLevelMeter.measure(run(changer, silence)).rmsDB > -40)

        changer.parameters.echoMix = 0
        #expect(AudioLevelMeter.measure(run(changer, silence)).rmsDB < -80)
        changer.parameters.echoMix = 0.6
        #expect(AudioLevelMeter.measure(run(changer, silence)).rmsDB < -80, "старый хвост эха")

        changer.parameters.hallMix = 0.5
        changer.parameters.hallSize = 1
        _ = run(changer, sine(440, seconds: 0.2))
        changer.parameters.echoMix = 0
        let hallTail = run(changer, silence)
        #expect(AudioLevelMeter.measure(hallTail).rmsDB > -45)
        changer.parameters.hallMix = 0
        #expect(AudioLevelMeter.measure(run(changer, silence)).rmsDB < -80)
    }

    /// Выключено — звук без изменений.
    @Test func offPassesThrough() {
        let changer = VoiceChanger(sampleRate: Self.rate)
        let input = sine(440, seconds: 0.1)
        #expect(run(changer, input) == input)
    }

    /// Старое сохранение («Выше / ниже» +7, «Робот») читается в новые параметры.
    @Test func legacySettingsMigrate() throws {
        let pitch = try JSONDecoder().decode(AudioProcessingSettings.self,
                                             from: Data(#"{"voiceEffect":"pitch","pitchSemitones":7}"#.utf8))
        #expect(pitch.voiceEnabled && pitch.voice.pitch == 7)
        let robot = try JSONDecoder().decode(AudioProcessingSettings.self, from: Data(#"{"voiceEffect":"robot"}"#.utf8))
        #expect(robot.voiceEnabled && robot.voicePresetID == VoicePreset.robot.id)
        let off = try JSONDecoder().decode(AudioProcessingSettings.self, from: Data(#"{"voiceEffect":"off"}"#.utf8))
        #expect(!off.voiceEnabled)
    }
}
