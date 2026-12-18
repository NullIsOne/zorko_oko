import Foundation
import Testing
import ZorkoCore
import ZvonkoTestSupport
@testable import ZvonkoInputKinect
@testable import ZvonkoProcessing

/// Звук Kinect: 4 канала Int32 16 кГц → Float32 → конвейер (48 кГц моно), счётчик потерь.
@Suite struct KinectAudioTests {
    /// Четыре массива микрофонов раскладываются по каналам, Int32 → −1…1.
    @Test func interleavesFourMics() {
        var m1: [Int32] = [Int32.max, 0]
        var m2: [Int32] = [Int32.min, 1 << 30]
        var m3: [Int32] = [0, -(1 << 30)]
        var m4: [Int32] = [1 << 29, 0]
        var out = [Float](repeating: 9, count: 8)
        m1.withUnsafeMutableBufferPointer { p1 in
            m2.withUnsafeMutableBufferPointer { p2 in
                m3.withUnsafeMutableBufferPointer { p3 in
                    m4.withUnsafeMutableBufferPointer { p4 in
                        out.withUnsafeMutableBufferPointer { dst in
                            guard let a = p1.baseAddress, let b = p2.baseAddress, let c = p3.baseAddress, let d = p4.baseAddress,
                                  let base = dst.baseAddress
                            else {
                                return
                            }
                            KinectAudioFormat.interleave([a, b, c, d].map { UnsafePointer($0) }, frames: 2, into: base)
                        }
                    }
                }
            }
        }
        #expect(abs(out[0] - 1) < 1e-6)
        #expect(out[1] == -1)
        #expect(out[2] == 0)
        #expect(out[3] == 0.25)
        #expect(out[4] == 0)
        #expect(out[5] == 0.5)
        #expect(out[6] == -0.5)
        #expect(out[7] == 0)
    }

    /// Фейковый Kinect: 4 одинаковых канала синуса −58 dBFS 16 кГц → конвейер отдаёт 48 кГц моно того же уровня,
    /// а автоусиление поднимает его к норме речи.
    @Test func fourChannelChunkThroughPipeline() {
        let off = AudioPipeline(settings: .off)
        let sink = FakeAudioSink()
        off.sink = sink
        for index in 0 ..< 50 {
            off.process(SyntheticAudio.sine(amplitude: SyntheticAudio.sineAmplitude(rmsDB: -58), sampleRate: 16000,
                                            channels: 4, startFrame: index * 320))
        }
        #expect(abs(sink.samples.count - 48000) < 200)
        #expect(abs(AudioLevelMeter.measure(Array(sink.samples.suffix(24000))).rmsDB - -58) < 0.5)
    }

    /// Имитация: пачки по `burst` кадров с периодом `burst / 16000` (± `jitter`), выдача каждые 10 мс.
    /// `skip` — номера пачек, которые теряются целиком. `speed` — во сколько раз часы Kinect быстрее.
    func simulate(seconds: Double, burst: Int = 4096, jitter: Double = 0, skip: Set<Int> = [], speed: Double = 1)
        -> (pacer: AudioPacer, delivered: Int, firstOutput: Double?) {
        let pacer = AudioPacer(channelCount: 4, sampleRate: 16000)
        let period = Double(burst) / 16000 / speed
        let chunk = [Float](repeating: 0.1, count: burst * 4)
        var nextBurst = 0
        var delivered = 0
        var firstOutput: Double?
        var now = 0.0
        while now < seconds {
            let wobble = jitter * (nextBurst % 2 == 0 ? 1 : -1)
            while Double(nextBurst) * period + wobble <= now {
                if !skip.contains(nextBurst) {
                    chunk.withUnsafeBufferPointer { buffer in
                        if let base = buffer.baseAddress {
                            pacer.write(base, frames: burst)
                        }
                    }
                }
                nextBurst += 1
            }
            if let out = pacer.pull(now: now) {
                delivered += out.count / 4
                firstOutput = firstOutput ?? now
            }
            now += 0.01
        }
        return (pacer, delivered, firstOutput)
    }

    /// Пачки по 256 мс без потерь (как libfreenect на macOS): ни одной вставки тишины, а выдано столько же,
    /// сколько прошло времени после запуска.
    @Test func burstsWithoutLossInsertNothing() throws {
        let (pacer, delivered, first) = simulate(seconds: 20)
        let started = try #require(first)
        #expect(pacer.stats.inserted == 0)
        #expect(pacer.stats.reprimes == 0)
        // Выдача идёт в реальном темпе: 16 000 кадров в секунду с точностью до одного куска.
        #expect(abs(Double(delivered) - (20 - started) * 16000) < 200)
        // Задержка ограничена: в буфере не больше запаса плюс пачка.
        #expect(pacer.stats.received - delivered - pacer.stats.dropped <= pacer.primeFrames + 4096)
    }

    /// Пачки опаздывают на ±40 мс — всё ещё без вставок.
    @Test func jitteryBurstsInsertNothing() {
        let (pacer, _, _) = simulate(seconds: 20, jitter: 0.04)
        #expect(pacer.stats.inserted == 0)
    }

    /// Пропала целая пачка — вставляется тишина примерно на её длину, не больше.
    @Test func lostBurstIsFilled() {
        let (pacer, _, _) = simulate(seconds: 10, skip: [20])
        // Тишина — одним куском: недостающее плюс добор запаса (не больше запаса и пачки).
        #expect(pacer.stats.gaps == 1)
        #expect(pacer.stats.inserted > 1000 && pacer.stats.inserted <= pacer.primeFrames + 4096, "вставлено \(pacer.stats.inserted)")
        #expect(pacer.stats.reprimes == 0)
    }

    /// Часы Kinect спешат на 1%: лишнее выбрасывается, задержка не растёт.
    @Test func fasterSourceIsTrimmed() {
        let (pacer, delivered, _) = simulate(seconds: 60, speed: 1.01)
        #expect(pacer.stats.dropped > 0)
        #expect(pacer.stats.received - delivered - pacer.stats.dropped <= pacer.maxFrames + 4096)
    }

    /// Звук пропал совсем — после полсекунды тишины снова ждём запуска, тишину не льём бесконечно.
    @Test func stalledSourceReprimes() {
        let (pacer, _, _) = simulate(seconds: 6, skip: Set(20 ..< 100))
        #expect(pacer.stats.reprimes == 1)
        #expect(pacer.stats.inserted < 16000)
    }
}
