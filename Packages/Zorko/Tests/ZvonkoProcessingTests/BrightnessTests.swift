import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// «Яркость» звука для голограммы в такт речи: гласные и гул — низко, шипящие — высоко.
@Suite struct BrightnessTests {
    @Test func lowToneIsDarkHissIsBright() {
        let vowel = SyntheticAudio.sine(frequency: 200, amplitude: 0.3, duration: 0.02)
        #expect(AudioLevelMeter.brightness(vowel) < 0.05)
        let hiss = SyntheticAudio.noise(amplitude: 0.3, duration: 0.02, sampleRate: 48000, seed: 3)
        #expect(AudioLevelMeter.brightness(hiss) > 0.8)

        var meter = AudioLevelMeter()
        for index in 0 ..< 20 {
            meter.process(SyntheticAudio.noise(amplitude: 0.3, duration: 0.01, sampleRate: 48000, seed: UInt64(index)))
        }
        #expect(meter.process(hiss).brightness > 0.8)
    }
}
