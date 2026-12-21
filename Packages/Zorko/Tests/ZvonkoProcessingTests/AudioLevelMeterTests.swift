import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

@Suite struct AudioLevelMeterTests {
    /// Подать `seconds` секунд кусками по 20 мс.
    func feed(_ meter: inout AudioLevelMeter, seconds: Double, _ make: (Int) -> AudioChunk) -> AudioLevel {
        var level = AudioLevel.silence
        for index in 0 ..< Int((seconds / 0.02).rounded()) {
            level = meter.process(make(index))
        }
        return level
    }

    @Test func measuresSineAndSilence() {
        let sine = SyntheticAudio.sine(amplitude: SyntheticAudio.sineAmplitude(rmsDB: -20), duration: 0.1)
        let (rms, peak) = AudioLevelMeter.measure(sine.samples)
        #expect(abs(rms - -20) < 0.1)
        #expect(abs(peak - (-20 + 3.01)) < 0.1)

        let (silentRMS, silentPeak) = AudioLevelMeter.measure(SyntheticAudio.silence().samples)
        #expect(silentRMS == AudioLevel.floorDB)
        #expect(silentPeak == AudioLevel.floorDB)
    }

    @Test func envelopeFollowsLevel() {
        var meter = AudioLevelMeter()
        let loud = SyntheticAudio.sineAmplitude(rmsDB: -12)
        let level = feed(&meter, seconds: 0.5) { SyntheticAudio.sine(amplitude: loud, startFrame: $0 * 960) }
        #expect(abs(level.envelopeDB - -12) < 0.5)
        #expect(level.meterValue > 0.75)

        // Спад медленнее роста: через 40 мс тишины огибающая ещё заметно выше пола.
        let after = feed(&meter, seconds: 0.04) { _ in SyntheticAudio.silence() }
        #expect(after.envelopeDB > -40)
        let settled = feed(&meter, seconds: 3) { _ in SyntheticAudio.silence() }
        #expect(settled.envelopeDB < -80)
        #expect(settled.meterValue == 0)
    }

    /// Постоянный шум комнаты — не речь, даже громкий.
    @Test func steadyNoiseIsNotSpeech() {
        var meter = AudioLevelMeter()
        let level = feed(&meter, seconds: 3) { SyntheticAudio.noise(amplitude: 0.05, seed: UInt64($0 + 1)) }
        #expect(!level.isSpeaking)
        #expect(level.envelopeDB > -35)
    }

    /// Голос над шумом — речь; после паузы признак держится `hold`, потом гаснет.
    @Test func speechOverNoise() {
        var meter = AudioLevelMeter()
        let noise = { (index: Int) in SyntheticAudio.noise(amplitude: 0.003, seed: UInt64(index + 1)) }
        #expect(!feed(&meter, seconds: 2, noise).isSpeaking)

        let voice = SyntheticAudio.sineAmplitude(rmsDB: -25)
        #expect(feed(&meter, seconds: 0.3) { SyntheticAudio.sine(amplitude: voice, startFrame: $0 * 960) }.isSpeaking)
        // Короткая пауза между словами: речь ещё идёт.
        #expect(feed(&meter, seconds: 0.1, noise).isSpeaking)
        #expect(!feed(&meter, seconds: 1, noise).isSpeaking)
    }

    /// Kinect без усиления: голос −58 dBFS над шумом −80 dBFS — тоже речь (порог над шумом, а не абсолютный).
    @Test func quietKinectVoiceIsSpeech() {
        var meter = AudioLevelMeter()
        let noise = { (index: Int) in
            SyntheticAudio.noise(amplitude: powf(10, -80 / 20) * sqrtf(3), sampleRate: 16000, channels: 4,
                                 seed: UInt64(index + 1))
        }
        #expect(!feed(&meter, seconds: 2, noise).isSpeaking)
        let voice = SyntheticAudio.sineAmplitude(rmsDB: -58)
        let level = feed(&meter, seconds: 0.3) {
            SyntheticAudio.sine(amplitude: voice, sampleRate: 16000, channels: 4, startFrame: $0 * 320)
        }
        #expect(level.isSpeaking)
    }

    @Test func resetForgetsLevel() {
        var meter = AudioLevelMeter()
        _ = feed(&meter, seconds: 0.3) { SyntheticAudio.sine(amplitude: 0.5, startFrame: $0 * 960) }
        meter.reset()
        #expect(meter.level == .silence)
        #expect(meter.noiseFloorDB == AudioLevel.floorDB)
    }

    @Test func monoMixAveragesChannels() {
        let stereo = AudioChunk(samples: [1, 0, 0.5, 0.5, -1, 1], channelCount: 2, sampleRate: 48000)
        #expect(AudioMix.mono(stereo) == [0.5, 0.5, 0])
        let mono = AudioChunk(samples: [0.1, 0.2], channelCount: 1, sampleRate: 48000)
        #expect(AudioMix.mono(mono) == [0.1, 0.2])
    }

    @Test func pipelineReportsLevel() {
        let pipeline = AudioPipeline()
        var level = AudioLevel.silence
        for index in 0 ..< 25 {
            level = pipeline.process(SyntheticAudio.sine(amplitude: SyntheticAudio.sineAmplitude(rmsDB: -20),
                                                         startFrame: index * 960))
        }
        #expect(abs(level.envelopeDB - -20) < 0.5)
        pipeline.reset()
        #expect(pipeline.process(SyntheticAudio.silence()).envelopeDB == AudioLevel.floorDB)
    }
}
