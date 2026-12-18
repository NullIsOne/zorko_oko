import Accelerate
import Foundation
import Testing
import ZorkoCore
@testable import ZvonkoInputKinect
@testable import ZvonkoProcessing

/// Гудение на Kinect: весь путь звука (Int32 от libfreenect → упаковка → джиттер-буфер с таймером 10 мс ± 2 мс →
/// конвейер с шумоподавлением и усилением) не даёт тонов 50/100 Гц и гармоник и не рвёт синус на стыках кусков.
@Suite struct KinectHumTests {
    static let rate = 16000.0

    final class Collect: AudioSink, @unchecked Sendable {
        var samples: [Float] = []
        let deviceName = "test"
        var isConnected: Bool { true }
        func connectIfNeeded() -> Bool { true }
        func write(_ samples: UnsafeBufferPointer<Float>) { self.samples += samples }
        var isListened: Bool? { nil }
        var stats: AudioSinkStats { AudioSinkStats() }
        func disconnect() {}
    }

    /// Путь Kinect: пачки по 256 кадров вовремя, выдача таймером с дрожанием. `signal(i)` — отсчёт −1…1.
    func kinectPath(seconds: Double, settings: AudioProcessingSettings, signal: (Int) -> Float) -> [Float] {
        let total = Int((seconds + 1) * Self.rate) // с запасом: данные не кончаются раньше таймера
        let pipeline = AudioPipeline(settings: settings)
        let sink = Collect()
        pipeline.sink = sink
        let pacer = AudioPacer(channelCount: 4, sampleRate: Self.rate)
        var mic = [Int32](repeating: 0, count: 256)
        var scratch = [Float](repeating: 0, count: 256 * 4)
        var written = 0
        var now = 0.0
        var jitter: UInt64 = 1
        while now < seconds {
            // Всё, что «пришло» к этому моменту, плюс запас джиттер-буфера — пачками по 256.
            while written + 256 <= min(total, Int(now * Self.rate) + pacer.primeFrames + 256) {
                for index in 0 ..< 256 {
                    mic[index] = Int32(max(-1, min(1, signal(written + index))) * 2_147_483_000)
                }
                mic.withUnsafeBufferPointer { pointer in
                    guard let base = pointer.baseAddress else {
                        return
                    }
                    KinectAudioFormat.interleave([base, base, base, base], frames: 256, into: &scratch)
                }
                pacer.write(scratch, frames: 256)
                written += 256
            }
            if let samples = pacer.pull(now: now) {
                pipeline.process(AudioChunk(samples: samples, channelCount: 4, sampleRate: Self.rate))
            }
            jitter = jitter &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            now += 0.010 + Double(Int64(bitPattern: jitter >> 11) % 2000) / 1_000_000
        }
        #expect(pacer.stats.gaps == 0)
        return sink.samples
    }

    /// Амплитудный спектр последних 32768 отсчётов 48 кГц (окно Ханна), dBFS для синуса.
    func spectrumDB(_ samples: [Float]) -> [Float] {
        let count = 32768
        let log2n = vDSP_Length(15)
        let tail = Array(samples.suffix(count))
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: count, isHalfWindow: false)
        let windowed = vDSP.multiply(tail, window)
        var real = [Float](repeating: 0, count: count / 2)
        var imag = [Float](repeating: 0, count: count / 2)
        var magnitudes = [Float](repeating: 0, count: count / 2)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imag.withUnsafeMutableBufferPointer { imagBuffer in
                guard let realBase = realBuffer.baseAddress, let imagBase = imagBuffer.baseAddress,
                      let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
                else {
                    return
                }
                defer { vDSP_destroy_fftsetup(setup) }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(count / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(count / 2))
            }
        }
        return magnitudes.map { 20 * log10f(max($0 / Float(count / 2), 1e-12)) }
    }

    func level(_ spectrum: [Float], at hertz: Double) -> Float {
        let bin = Int((hertz * 32768 / 48000).rounded())
        return spectrum[max(1, bin - 2) ... bin + 2].max() ?? -240
    }

    /// Сетевой гул и его гармоники.
    static let humTones: [Double] = [50, 100, 150, 200, 250, 300]

    /// Синус проходит путь Kinect без разрывов: соседние отсчёты не прыгают сильнее, чем позволяет сам синус,
    /// и вне тона нет побочных частот (стыки по 10 мс дали бы жужжание 100 Гц и гармоники).
    @Test func sineIsContinuous() {
        var settings = AudioProcessingSettings.off
        settings.beamMode = .off
        let amplitude: Float = 0.1
        let out = kinectPath(seconds: 4, settings: settings) { amplitude * sinf(2 * .pi * 1000 * Float($0) / 16000) }
        let steady = Array(out.dropFirst(48000))
        let maxStep = zip(steady.dropFirst(), steady).map { abs($0 - $1) }.max() ?? 0
        // Наибольший шаг синуса 1 кГц при 48 кГц: A·2π·1000/48000 ≈ 0,0131.
        #expect(maxStep < amplitude * 2 * .pi * 1000 / 48000 * 1.2, "скачок \(maxStep)")
        let spectrum = spectrumDB(steady)
        #expect(level(spectrum, at: 1000) > -24)
        for tone in Self.humTones {
            #expect(level(spectrum, at: tone) < -90, "\(tone) Гц: \(level(spectrum, at: tone)) dB")
        }
    }

    /// Тишина у Kinect: шум −85 dBFS, сетевой гул 50 Гц −70 dBFS и постоянная составляющая −50 dBFS. Со всей
    /// обработкой по умолчанию (шумоподавление, нормализатор, автоусиление) гул и гармоники не поднимаются
    /// выше −60 dBFS, а пауза остаётся тихой.
    @Test func silenceHasNoHum() {
        var settings = AudioProcessingSettings()
        settings.echoCancellation = false
        var noise: UInt64 = 5
        let out = kinectPath(seconds: 8, settings: settings) { index in
            noise = noise &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Float(Double(Int64(bitPattern: noise >> 11)) / Double(1 << 53)) * 3.46
            return 0.003 + 0.000_45 * sinf(2 * .pi * 50 * Float(index) / 16000) + 0.000_056 * white
        }
        let spectrum = spectrumDB(out)
        for tone in Self.humTones {
            #expect(level(spectrum, at: tone) < -60, "\(tone) Гц: \(level(spectrum, at: tone)) dB")
        }
        #expect(AudioLevelMeter.measure(Array(out.suffix(96000))).rmsDB < -45)
    }

    /// ФВЧ дальнего микрофона: 50 Гц ослаблен на 18+ dB, речь (200 Гц и выше) почти не тронута, постоянной нет.
    @Test func highPassCutsHumKeepsVoice() {
        func gain(_ hertz: Float) -> Float {
            let filter = HighPassFilter()
            let input = (0 ..< 48000).map { sinf(2 * .pi * hertz * Float($0) / 48000) * 0.5 }
            let output = filter.process(input)
            return AudioLevelMeter.measure(Array(output.suffix(24000))).rmsDB
                - AudioLevelMeter.measure(Array(input.suffix(24000))).rmsDB
        }
        #expect(gain(50) < -18)
        #expect(gain(200) > -1)
        #expect(gain(1000) > -0.2)
        let dc = HighPassFilter().process([Float](repeating: 0.2, count: 48000))
        #expect(abs(dc.last ?? 1) < 0.001)
    }

    /// Автоусиление с VAD шумоподавления: в паузах усиление не растёт; цифровая тишина (вставки джиттер-буфера)
    /// не опускает шумовой пол — после неё шум не раздувается.
    @Test func autoGainHoldsInPauses() {
        let gain = AutoGain()
        let noise = (0 ..< 480).map { Float(($0 * 7919) % 200 - 100) / 100 * 0.001 } // около −63 dBFS
        for _ in 0 ..< 300 {
            _ = gain.process(noise, voiceProbability: 0.05)
        }
        #expect(gain.gainDB == 0)

        let plain = AutoGain()
        for step in 0 ..< 300 {
            _ = plain.process(step % 50 < 5 ? [Float](repeating: 0, count: 480) : noise)
        }
        // Шум без речи: подстройка по уровню над полом не срабатывает, раз пол не утянули нули.
        #expect(plain.gainDB < 6, "усиление \(plain.gainDB)")
    }
}
