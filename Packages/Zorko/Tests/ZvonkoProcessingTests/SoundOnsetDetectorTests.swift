import Foundation
import Testing
import ZorkoCore
@testable import ZvonkoProcessing

/// Резкие пики на синтетике: фон комнаты, хлопок (затухающий всплеск шума), нарастающий голос. Куски по 10 мс.
@Suite(.timeLimit(.minutes(1))) struct SoundOnsetDetectorTests {
    static let rate = 48000.0
    static let frames = 480

    /// Кусок номер `index`: тихий фон и то, что даёт `extra` по номеру сэмпла от начала записи.
    static func chunk(_ index: Int, extra: (Int) -> Float = { _ in 0 }) -> AudioChunk {
        var generator = SplitMix(seed: UInt64(index + 1))
        let samples = (0 ..< frames).map { offset -> Float in
            let noise = Float(generator.unit() * 2 - 1) * 0.003
            return noise + extra(index * frames + offset)
        }
        return AudioChunk(samples: samples, channelCount: 1, sampleRate: rate, time: Double(index * frames) / rate)
    }

    /// Хлопок с сэмпла `start`: шум с амплитудой `amplitude`, затухает за ~10 мс.
    static func clap(at start: Int, amplitude: Float = 0.5) -> (Int) -> Float {
        { sample in
            guard sample >= start, sample < start + 2400 else {
                return 0
            }
            var generator = SplitMix(seed: UInt64(sample))
            let decay = Float(exp(-Double(sample - start) / 480))
            return Float(generator.unit() * 2 - 1) * amplitude * decay
        }
    }

    func onsets(count: Int, extra: @escaping (Int) -> Float) -> [Double] {
        var detector = SoundOnsetDetector()
        return (0 ..< count).compactMap { detector.process(Self.chunk($0, extra: extra)) }
    }

    /// Хлопок на 0,5 с — один пик в том куске, где он начался; два хлопка через 0,3 с — два пика.
    @Test func clapIsOnset() {
        let one = onsets(count: 100, extra: Self.clap(at: 24000))
        #expect(one == [0.5])
        let two = onsets(count: 100) { Self.clap(at: 24000)($0) + Self.clap(at: 38400)($0) }
        #expect(two == [0.5, 0.8])
    }

    /// Отзвук и второй всплеск раньше 0,15 с — тот же звук.
    @Test func refractory() {
        let close = onsets(count: 100) { Self.clap(at: 24000)($0) + Self.clap(at: 27840)($0) }
        #expect(close == [0.5])
    }

    /// Голос нарастает за 150 мс и держится — не пик; тихий хлопок (ниже −50 dBFS) — тоже.
    @Test func speechAndQuietClapAreNot() {
        let voice = onsets(count: 100) { sample in
            guard sample >= 24000 else {
                return 0
            }
            let ramp = Float(min(Double(sample - 24000) / 7200, 1))
            return 0.3 * ramp * Float(sin(2 * Double.pi * 200 * Double(sample) / Self.rate))
        }
        #expect(voice.isEmpty)
        #expect(onsets(count: 100, extra: Self.clap(at: 24000, amplitude: 0.002)).isEmpty)
    }
}

// MARK: - Private

/// Простой воспроизводимый генератор.
private struct SplitMix {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}
