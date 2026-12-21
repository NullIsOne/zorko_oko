import Foundation
import ZorkoCore

/// Синтетический звук для тестов: синус, шум, тишина с известной громкостью.
public enum SyntheticAudio {
    /// Синус с амплитудой `amplitude` (RMS = amplitude/√2), одинаковый во всех каналах.
    public static func sine(frequency: Double = 440, amplitude: Float = 0.5, duration: TimeInterval = 0.02,
                            sampleRate: Double = 48000, channels: Int = 1, startFrame: Int = 0,
                            time: TimeInterval = 0) -> AudioChunk {
        let frames = Int((duration * sampleRate).rounded())
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0 ..< frames {
            let phase = 2 * Double.pi * frequency * Double(startFrame + frame) / sampleRate
            let value = amplitude * Float(sin(phase))
            for channel in 0 ..< channels {
                samples[frame * channels + channel] = value
            }
        }
        return AudioChunk(samples: samples, channelCount: channels, sampleRate: sampleRate, time: time)
    }

    /// Равномерный шум ±amplitude (RMS = amplitude/√3) с фиксированным зерном.
    public static func noise(amplitude: Float, duration: TimeInterval = 0.02, sampleRate: Double = 48000,
                             channels: Int = 1, seed: UInt64 = 1, time: TimeInterval = 0) -> AudioChunk {
        let count = Int((duration * sampleRate).rounded()) * channels
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        let samples = (0 ..< count).map { _ -> Float in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let unit = Float(state >> 40) / Float(1 << 24)
            return (unit * 2 - 1) * amplitude
        }
        return AudioChunk(samples: samples, channelCount: channels, sampleRate: sampleRate, time: time)
    }

    public static func silence(duration: TimeInterval = 0.02, sampleRate: Double = 48000, channels: Int = 1,
                               time: TimeInterval = 0) -> AudioChunk {
        let count = Int((duration * sampleRate).rounded()) * channels
        return AudioChunk(samples: [Float](repeating: 0, count: count), channelCount: channels,
                          sampleRate: sampleRate, time: time)
    }

    /// Амплитуда синуса, у которого RMS равен `decibels` dBFS.
    public static func sineAmplitude(rmsDB decibels: Float) -> Float {
        powf(10, decibels / 20) * sqrtf(2)
    }
}
