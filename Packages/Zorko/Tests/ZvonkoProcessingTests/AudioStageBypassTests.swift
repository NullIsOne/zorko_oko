import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Обход звеньев (Debug, A/B краёв слов) и отводы после звеньев.
@Suite struct AudioStageBypassTests {
    /// 0,5 с тихой комнаты, потом тон −40 dBFS (6 с) через конвейер с автоусилением; RMS выхода за последнюю секунду.
    func outputLevel(bypass: Set<AudioStage>) -> Float {
        var settings = AudioProcessingSettings.off
        settings.autoGain = true
        let pipeline = AudioPipeline(settings: settings)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        pipeline.bypass = bypass
        let amplitude = SyntheticAudio.sineAmplitude(rmsDB: -40)
        for index in 0 ..< 650 {
            let chunk = index < 50
                ? SyntheticAudio.noise(amplitude: 0.000_17, duration: 0.01, seed: UInt64(index + 1))
                : SyntheticAudio.sine(frequency: 300, amplitude: amplitude, duration: 0.01, startFrame: index * 480)
            pipeline.processLevels(chunk)
        }
        return AudioLevelMeter.measure(Array(sink.samples.suffix(48000))).rmsDB
    }

    /// Автоусиление поднимает тихий тон (−40 dBFS) к цели −20; в обходе звук идёт мимо него как есть.
    @Test func bypassedStagePassesSoundUnchanged() {
        let boosted = outputLevel(bypass: [])
        let bypassed = outputLevel(bypass: [.autoGain])
        #expect(abs(boosted - -20) < 2, "с автоусилением \(boosted) dBFS")
        #expect(abs(bypassed - -40) < 1, "в обходе \(bypassed) dBFS")
    }

    /// Луч и пересчёт частоты обойти нельзя: без них нет моно 48 кГц.
    @Test func beamAndResampleAreNotBypassable() {
        let pipeline = AudioPipeline()
        pipeline.bypass = Set(AudioStage.allCases)
        #expect(!pipeline.bypass.contains(.beam))
        #expect(!pipeline.bypass.contains(.resample))
        #expect(pipeline.bypass.contains(.noiseSuppression))
    }

    /// Отводы идут по порядку цепочки, каждый — со своей частотой (луч 0,3: с постфильтром и шлюзом).
    @Test func tapsFollowChainOrder() {
        var settings = AudioProcessingSettings.off
        settings.beamMode = .straight
        settings.beamWidth = 0.3
        settings.autoGain = true
        let pipeline = AudioPipeline(settings: settings)
        final class Order: @unchecked Sendable {
            let lock = NSLock()
            var stages: [(AudioStage, Double)] = []
        }
        let order = Order()
        pipeline.stageTap = { stage, _, rate in order.lock.withLock { order.stages.append((stage, rate)) } }
        pipeline.processLevels(SyntheticAudio.sine(amplitude: 0.01, duration: 0.01, sampleRate: 16000, channels: 4))
        let stages = order.lock.withLock { order.stages }
        #expect(stages.map(\.0) == [.beam, .postFilter, .resample, .highPass, .humNotch, .autoGain, .directionalGate])
        #expect(stages.first?.1 == 16000)
        #expect(stages.last?.1 == 48000)
    }
}
