import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Направление звука (GCC-PHAT) и луч delay-and-sum на синтетическом массиве Kinect.
@Suite struct BeamTests {
    static let rate = 16000.0
    let geometry = MicArrayGeometry.kinect

    /// Точная дробная задержка для синтеза (длинный windowed sinc, независимо от `FractionalDelay`).
    static func delayed(_ signal: [Float], by delay: Double) -> [Float] {
        let half = 32
        let whole = Int(delay.rounded(.down))
        let fraction = delay - Double(whole)
        var taps = [Double](repeating: 0, count: 2 * half + 1)
        for index in taps.indices {
            let x = Double(index - half) - fraction
            let sinc = abs(x) < 1e-12 ? 1 : sin(.pi * x) / (.pi * x)
            let window = 0.42 + 0.5 * cos(.pi * x / Double(half + 1)) + 0.08 * cos(2 * .pi * x / Double(half + 1))
            taps[index] = sinc * window
        }
        var output = [Float](repeating: 0, count: signal.count)
        for n in signal.indices {
            var sum = 0.0
            for (index, tap) in taps.enumerated() {
                let source = n - whole - (index - half)
                if source >= 0, source < signal.count {
                    sum += Double(signal[source]) * tap
                }
            }
            output[n] = Float(sum)
        }
        return output
    }

    /// Шум из направления `degrees`, услышанный каждым микрофоном (4 канала, чередуются).
    func arrayChunk(from degrees: Double, seconds: Double = 2, seed: UInt64 = 3) -> AudioChunk {
        let source = SyntheticAudio.noise(amplitude: 0.2, duration: seconds, sampleRate: Self.rate, seed: seed).samples
        let channels = (0 ..< 4).map { index in
            // +20 сэмплов, чтобы все задержки были положительными.
            Self.delayed(source, by: 20 + geometry.arrivalDelay(index: index, degrees: degrees, sampleRate: Self.rate))
        }
        var samples = [Float](repeating: 0, count: source.count * 4)
        for frame in source.indices {
            for channel in 0 ..< 4 {
                samples[frame * 4 + channel] = channels[channel][frame]
            }
        }
        return AudioChunk(samples: samples, channelCount: 4, sampleRate: Self.rate)
    }

    func split(_ chunk: AudioChunk, every frames: Int) -> [AudioChunk] {
        stride(from: 0, to: chunk.frameCount, by: frames).map { start in
            let end = min(start + frames, chunk.frameCount)
            return AudioChunk(samples: Array(chunk.samples[start * 4 ..< end * 4]), channelCount: 4, sampleRate: Self.rate)
        }
    }

    func rms(_ samples: [Float]) -> Float { AudioLevelMeter.measure(samples).rmsDB }

    /// Дробная задержка: синус задерживается на 3,3 сэмпла (плюс постоянная часть фильтра) без искажений.
    @Test func fractionalDelayShiftsSine() {
        var delay = FractionalDelay(delay: 3.3)
        let sine = SyntheticAudio.sine(frequency: 500, amplitude: 0.5, duration: 0.2, sampleRate: Self.rate).samples
        var result: [Float] = []
        for start in stride(from: 0, to: sine.count, by: 160) {
            result += delay.process(Array(sine[start ..< min(start + 160, sine.count)]))
        }
        let total = 3.3 + FractionalDelay.baseDelay
        for n in 200 ..< 400 {
            let expected = 0.5 * Float(sin(2 * .pi * 500 * (Double(n) - total) / Self.rate))
            #expect(abs(result[n] - expected) < 0.01)
        }
    }

    /// GCC-PHAT находит направление с точностью в несколько градусов.
    @Test(arguments: [-40.0, 0, 25, 60])
    func estimatesDirection(degrees: Double) throws {
        let estimator = DirectionEstimator(geometry: geometry, sampleRate: Self.rate)
        var last: SoundDirection?
        for chunk in split(arrayChunk(from: degrees), every: 320) {
            last = estimator.process(chunk) ?? last
        }
        let direction = try #require(last)
        #expect(abs(direction.degrees - degrees) < 6, "оценка \(direction.degrees)")
        #expect(direction.confidence > 0.3)
    }

    /// Луч прямо: звук сбоку (60°) тише звука спереди.
    @Test func beamAttenuatesSideSound() {
        func beamOutput(from degrees: Double) -> [Float] {
            let beam = Beamformer(geometry: geometry, sampleRate: Self.rate)
            return split(arrayChunk(from: degrees), every: 320).flatMap { beam.process($0) }
        }
        let front = rms(Array(beamOutput(from: 0).suffix(16000)))
        let side = rms(Array(beamOutput(from: 60).suffix(16000)))
        #expect(front - side > 3, "спереди \(front) dB, сбоку \(side) dB")
    }

    /// Луч, повёрнутый на источник, возвращает ему громкость.
    @Test func steeredBeamFollowsSource() {
        let beam = Beamformer(geometry: geometry, sampleRate: Self.rate)
        beam.steer(to: 60)
        let towards = rms(Array(split(arrayChunk(from: 60), every: 320).flatMap { beam.process($0) }.suffix(16000)))
        let straight = Beamformer(geometry: geometry, sampleRate: Self.rate)
        let away = rms(Array(split(arrayChunk(from: 60), every: 320).flatMap { straight.process($0) }.suffix(16000)))
        #expect(towards - away > 3)
    }

    /// Конвейер: «на звук» поворачивает луч к говорящему, «прямо» держит 0°, «выкл» — без луча.
    @Test func pipelineModes() {
        func run(_ mode: BeamMode, showsDirection: Bool = false) -> AudioLevels {
            var settings = AudioProcessingSettings.off
            settings.beamMode = mode
            let pipeline = AudioPipeline(settings: settings)
            pipeline.showsDirection = showsDirection
            var levels = AudioLevels.silence
            // Пауза, потом голос с 40°: признак «говорит» появляется на голосе.
            for _ in 0 ..< 25 {
                levels = pipeline.processLevels(AudioChunk(samples: [Float](repeating: 0, count: 320 * 4), channelCount: 4,
                                                           sampleRate: Self.rate))
            }
            for chunk in split(arrayChunk(from: 40, seconds: 3), every: 320) {
                levels = pipeline.processLevels(chunk)
            }
            return levels
        }
        let follow = run(.followSound)
        #expect(abs((follow.beam ?? 0) - 40) < 10, "луч \(String(describing: follow.beam))")
        #expect(abs((follow.direction?.degrees ?? 0) - 40) < 8)
        #expect(run(.straight).beam == 0)
        #expect(run(.off).beam == nil)
        // Направление считаем, только когда его показывают (окно «Звук») или луч идёт «на звук».
        #expect(run(.straight).direction == nil && run(.off).direction == nil)
        #expect(abs((run(.off, showsDirection: true).direction?.degrees ?? 0) - 40) < 8)
    }
}
