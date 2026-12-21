import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoProcessing

/// Направленный шлюз узкого луча: звук не из луча прикрывается, из луча — нет, начало слова сохраняется,
/// в тишине шлюз держит состояние, цель следует за лучом.
@Suite struct DirectionalGateTests {
    static let rate = 16000.0
    let geometry = MicArrayGeometry.kinect

    func settle(_ gate: DirectionalGate, chunks: Int = 100) -> Float {
        for _ in 0 ..< chunks {
            _ = gate.process([Float](repeating: 0.1, count: 480))
        }
        return gate.gain
    }

    @Test func opensInBeamClosesOutside() {
        let gate = DirectionalGate()
        gate.update(SoundDirection(degrees: 55, confidence: 0.6), target: 0, speaking: true)
        #expect(abs(20 * log10f(settle(gate)) - gate.depthDB) < 0.5)
        gate.update(SoundDirection(degrees: 4, confidence: 0.4), target: 0, speaking: true)
        #expect(settle(gate, chunks: 5) > 0.95) // открывается за 10 мс
        // Размытое направление (отражения, сосед издалека) при звуке — тоже закрывает, но не в хвосте слова
        // из луча (`tailHold`, см. `keepsTailOfWordFromBeam`).
        _ = settle(gate, chunks: 35)
        gate.update(SoundDirection(degrees: 2, confidence: 0.1), target: 0, speaking: true)
        #expect(!gate.isOpen)
        // В тишине держит состояние: это не экспандер пауз.
        gate.update(SoundDirection(degrees: 70, confidence: 0.1), target: 0, speaking: false)
        #expect(!gate.isOpen)
        gate.update(SoundDirection(degrees: 1, confidence: 0.5), target: 0, speaking: false)
        #expect(gate.isOpen)
        gate.update(SoundDirection(degrees: 70, confidence: 0.1), target: 0, speaking: false)
        #expect(gate.isOpen)
    }

    /// Хвост слова из луча: размытые оценки (затухание, отражения) `tailHold` после уверенной оценки в луче
    /// шлюз не закрывают, а уверенная оценка не из луча (сосед заговорил сразу после) — закрывает сразу.
    /// Время — по длине обработанного звука, без часов.
    @Test func keepsTailOfWordFromBeam() {
        let gate = DirectionalGate()
        gate.update(SoundDirection(degrees: 3, confidence: 0.5), target: 0, speaking: true)
        _ = settle(gate, chunks: 20) // 200 мс
        gate.update(SoundDirection(degrees: 30, confidence: 0.1), target: 0, speaking: true)
        #expect(gate.isOpen)
        #expect(settle(gate, chunks: 5) > 0.99)
        gate.update(SoundDirection(degrees: 60, confidence: 0.6), target: 0, speaking: true)
        #expect(!gate.isOpen)

        gate.update(SoundDirection(degrees: 3, confidence: 0.5), target: 0, speaking: true)
        _ = settle(gate, chunks: 31) // 310 мс — хвост кончился
        gate.update(SoundDirection(degrees: 30, confidence: 0.1), target: 0, speaking: true)
        #expect(!gate.isOpen)
    }

    /// «За мной» и «на звук»: цель — направление луча, шлюз идёт за ним.
    @Test func followsBeamTarget() {
        let gate = DirectionalGate()
        gate.update(SoundDirection(degrees: 38, confidence: 0.5), target: 40, speaking: true)
        #expect(gate.isOpen)
        gate.update(SoundDirection(degrees: 0, confidence: 0.5), target: 40, speaking: true)
        #expect(!gate.isOpen)
    }

    /// Источник `degrees` на 4 микрофона, кусками по 10 мс (каналы чередуются).
    func chunks(_ source: [Float], from degrees: Double) -> [AudioChunk] {
        let channels = (0 ..< 4).map {
            BeamTests.delayed(source, by: 20 + geometry.arrivalDelay(index: $0, degrees: degrees, sampleRate: Self.rate))
        }
        return stride(from: 0, to: source.count - 160, by: 160).map { start in
            var samples = [Float](repeating: 0, count: 640)
            for index in 0 ..< 160 {
                for channel in 0 ..< 4 {
                    samples[index * 4 + channel] = channels[channel][start + index]
                }
            }
            return AudioChunk(samples: samples, channelCount: 4, sampleRate: Self.rate)
        }
    }

    /// «Речь»: шум со слоговой огибающей (4 слога в секунду) — измеритель входа слышит в ней речь.
    func syllables(seconds: Double, seed: UInt64) -> [Float] {
        let noise = SyntheticAudio.noise(amplitude: 0.05, duration: seconds, sampleRate: Self.rate, seed: seed).samples
        return noise.indices.map { index in
            let phase = Double.pi * 4 * Double(index) / Self.rate
            return noise[index] * Float(0.3 + 0.7 * pow(sin(phase), 2))
        }
    }

    /// Конвейер, луч прямо: тишина, сосед под 60° (1 с), пауза, владелец по центру (1 с). Выход по кадрам 10 мс.
    func run(width: Double) -> [Float] {
        var settings = AudioProcessingSettings.off
        settings.beamMode = .straight
        settings.beamWidth = width
        let pipeline = AudioPipeline(settings: settings)
        let sink = FakeAudioSink()
        pipeline.sink = sink
        let silence = { (seconds: Double) in [Float](repeating: 0, count: Int(seconds * Self.rate)) }
        let parts = chunks(silence(0.3), from: 0) + chunks(syllables(seconds: 1, seed: 11), from: 60)
            + chunks(silence(0.5), from: 0) + chunks(syllables(seconds: 1, seed: 12), from: 0)
        for chunk in parts {
            pipeline.process(chunk)
        }
        return stride(from: 0, to: sink.samples.count - 480, by: 480).map {
            AudioLevelMeter.measure(Array(sink.samples[$0 ..< $0 + 480])).rmsDB
        }
    }

    /// Узкий луч со шлюзом против луча без шлюза (ширина 0,6): сосед прикрыт сильнее, владелец — нет,
    /// и начало его слова (первые 100 мс с прихода звука) не срезано.
    @Test func pipelineGatesNeighborKeepsOwnerOnset() {
        let gated = run(width: 0), open = run(width: 0.6)
        func mean(_ frames: [Float], _ range: Range<Int>) -> Float {
            10 * log10f(frames[range].map { powf(10, $0 / 10) }.reduce(0, +) / Float(range.count))
        }
        func onset(_ frames: [Float]) -> Float {
            let steady = mean(frames, 230 ..< 270)
            let arrival = (180 ..< 230).first { frames[$0] > steady - 20 } ?? 180
            return mean(frames, arrival ..< arrival + 10) - steady
        }
        let neighborGated = mean(gated, 70 ..< 120) - mean(gated, 230 ..< 270)
        let neighborOpen = mean(open, 70 ..< 120) - mean(open, 230 ..< 270)
        #expect(neighborGated < -15, "сосед со шлюзом: \(neighborGated) dB")
        #expect(neighborGated < neighborOpen - 6, "шлюз добавил \(neighborOpen - neighborGated) dB")
        #expect(abs(onset(gated) - onset(open)) < 2, "начало слова: со шлюзом \(onset(gated)), без \(onset(open))")
    }
}
