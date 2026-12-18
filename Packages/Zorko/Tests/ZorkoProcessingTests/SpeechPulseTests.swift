import CoreImage
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Приватность в такт речи: громкость → пульс и вспышки, эффекты на них откликаются.
@Suite struct SpeechPulseTests {
    func level(_ envelope: Float, peak: Float? = nil, speaking: Bool = true) -> AudioLevel {
        AudioLevel(envelopeDB: envelope, peakDB: peak ?? envelope + 3, isSpeaking: speaking)
    }

    /// «Яркость» речи доходит до голограммы: шипящие — тон выше.
    @Test func toneFollowsBrightness() {
        var drive = SpeechDrive()
        var bright = level(-20)
        bright.brightness = 0.9
        for step in 0 ..< 10 {
            drive.update(bright, now: Double(step) * 0.03)
        }
        #expect(drive.current(now: 0.3).tone > 0.8)
    }

    @Test func silenceGivesNoPulse() {
        var drive = SpeechDrive()
        drive.update(level(-20, speaking: false), now: 0)
        #expect(drive.current(now: 0) == .silent)
    }

    /// Громче речь — сильнее пульс; после речи гаснет за доли секунды.
    @Test func pulseFollowsLoudness() {
        var quiet = SpeechDrive()
        quiet.update(level(-40), now: 0)
        var loud = SpeechDrive()
        loud.update(level(-15), now: 0)
        #expect(loud.current(now: 0).pulse > quiet.current(now: 0).pulse)
        #expect(loud.current(now: 0).pulse > 0.8)
        #expect(loud.current(now: 1).pulse < 0.01)
    }

    /// Пик выше огибающей на 6 dB — вспышка, гаснет за ~0,25 с.
    @Test func peakFlashes() {
        var drive = SpeechDrive()
        drive.update(level(-25, peak: -10), now: 0)
        #expect(drive.current(now: 0).flash == 1)
        #expect(drive.current(now: 0.25).flash < 0.4)
        var steady = SpeechDrive()
        steady.update(level(-25), now: 0)
        #expect(steady.current(now: 0).flash == 0)
    }

    @Test func settingTurnsItOff() {
        var settings = EffectSettings()
        settings.speechReactive = false
        let configuration = EffectsConfiguration(settings: settings, speech: SpeechPulse(pulse: 1, flash: 1))
        #expect(configuration.activeSpeech == .silent)
        let decoded = try? JSONDecoder().decode(EffectSettings.self, from: Data("{}".utf8))
        #expect(decoded?.speechReactive == true)
    }

    /// Силуэт: когда говорят, светлого контура больше (он толще).
    @Test func silhouetteContourPulses() throws {
        var settings = EffectSettings()
        settings.privacy = .silhouette
        let extent = CGRect(x: 0, y: 0, width: 64, height: 48)
        let image = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2)).cropped(to: extent)
        let mask = CIImage(color: .white).cropped(to: CGRect(x: 16, y: 12, width: 32, height: 24))
            .composited(over: CIImage(color: .black).cropped(to: extent))
        func whitePixels(_ pulse: Double) throws -> Int {
            var effect = PersonEffect(settings: settings, images: BackgroundImages())
            effect.speech = SpeechPulse(pulse: pulse)
            let output = effect.apply(to: image, mask: mask)
            let context = CIContext(options: [.workingColorSpace: NSNull()])
            var pixels = [UInt8](repeating: 0, count: 64 * 48 * 4)
            context.render(output, toBitmap: &pixels, rowBytes: 64 * 4, bounds: extent, format: .RGBA8, colorSpace: nil)
            return stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] > 200 && pixels[$0 + 1] > 200 }.count
        }
        #expect(try whitePixels(1) > whitePixels(0))
    }
}
