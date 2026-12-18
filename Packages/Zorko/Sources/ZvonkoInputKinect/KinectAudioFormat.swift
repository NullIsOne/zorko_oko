import Accelerate
import Foundation
import ZorkoCore

/// Формат микрофонов Kinect через libfreenect: 4 канала (слева направо), 16 кГц, Int32.
public enum KinectAudioFormat {
    public static let channelCount = 4
    public static let sampleRate: Double = 16000
    /// Int32 → Float −1…1.
    public static let scale: Float = 1 / 2_147_483_648

    /// Четыре массива Int32 → чередующиеся Float32 (m1 m2 m3 m4 m1 …) в `output` (не меньше `frames × 4`).
    public static func interleave(_ mics: [UnsafePointer<Int32>], frames: Int, into output: UnsafeMutablePointer<Float>) {
        let channels = min(mics.count, channelCount)
        let length = vDSP_Length(frames)
        for channel in 0 ..< channelCount {
            if channel < channels {
                vDSP_vflt32(mics[channel], 1, output + channel, vDSP_Stride(channelCount), length)
            } else {
                vDSP_vclr(output + channel, vDSP_Stride(channelCount), length)
            }
        }
        var factor = scale
        vDSP_vsmul(output, 1, &factor, output, 1, vDSP_Length(frames * channelCount))
    }
}

/// Джиттер-буфер для пачечной доставки звука. libfreenect на macOS собран с `PKTS_PER_XFER 128`, поэтому звук
/// Kinect приходит пачками примерно раз в 200–260 мс (окна по 256 сэмплов при этом не теряются). Буфер копит пачки
/// и отдаёт конвейеру ровно `sampleRate` сэмплов в секунду по часам Mac, кусками по ~10 мс.
///
/// - Запуск: ждём `primeFrames` (пачка плюс запас) и лишнее сверх этого выбрасываем, чтобы задержка была
///   минимальной: в среднем запас плюс полпачки.
/// - Тишина вставляется, только если данных не оказалось к моменту выдачи — то есть пачка опоздала больше
///   чем на запас или окна правда потерялись. Пауза между пачками потерей не считается. После такого пропуска
///   запас добирается тишиной одним куском (`rebuilding`), иначе пропуски шли бы мелко на каждой пачке.
/// - Источник спешит (часы Kinect быстрее) — копится сверх `maxFrames`, выбрасываем до `primeFrames`.
/// - Данных нет дольше `stallFrames` — снова ждём запуска (источник встал, его поднимет сторож).
///
/// Запись — с потока Kinect, выдача — с потока таймера; общий только `AudioRingBuffer` (потокобезопасный),
/// счётчики выдачи — у потока таймера.
public final class AudioPacer: @unchecked Sendable {
    public let channelCount: Int
    public let sampleRate: Double
    public let primeFrames: Int
    public let maxFrames: Int
    public let stallFrames: Int

    private let ring: AudioRingBuffer
    private let lock = NSLock()
    // Под `lock`.
    private var primed = false
    /// После пропуска: выдаём тишину, пока в буфере снова не наберётся запас.
    private var rebuilding = false
    private var lastPull: TimeInterval?
    private var carry = 0.0
    private var underrunFrames = 0
    private var lockedStats = Stats()

    public struct Stats: Sendable, Equatable {
        /// Сколько кадров пришло, выдано, вставлено тишиной и выброшено.
        public var received = 0
        public var delivered = 0
        public var inserted = 0
        public var dropped = 0
        /// Сколько раз заново ждали запуска и сколько было пропусков (каждый — одним куском тишины).
        public var reprimes = 0
        public var gaps = 0
    }

    /// `prime` — запас на пачку и опоздание, с; `max` — сколько копить, пока не начнём выбрасывать.
    public init(channelCount: Int, sampleRate: Double, prime: TimeInterval = 0.4, max: TimeInterval = 0.8,
                stall: TimeInterval = 0.5) {
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        primeFrames = Int(prime * sampleRate)
        maxFrames = Int(max * sampleRate)
        stallFrames = Int(stall * sampleRate)
        ring = AudioRingBuffer(capacity: Int(sampleRate * 2), channelCount: channelCount)
    }

    public var stats: Stats { lock.withLock { lockedStats } }

    /// Задержка, которую добавляет буфер в установившемся режиме, с (в среднем).
    public var averageLatency: TimeInterval { Double(primeFrames) / sampleRate / 2 }

    /// Пачка от устройства (каналы чередуются).
    public func write(_ samples: UnsafePointer<Float>, frames: Int) {
        ring.write(samples, frames: frames)
        lock.withLock { lockedStats.received += frames }
    }

    /// Сколько кадров положено выдать к моменту `now`; nil — ещё ждём запуска или выдавать нечего.
    /// Возвращает чередующиеся сэмплы.
    public func pull(now: TimeInterval) -> [Float]? {
        lock.withLock { () -> [Float]? in
            if !primed {
                guard ring.available >= primeFrames else {
                    return nil
                }
                // Лишнее сверх запаса — выбросить: задержка не должна зависеть от того, когда начали.
                lockedStats.dropped += ring.discard(keeping: primeFrames)
                primed = true
                lastPull = now
                carry = 0
                underrunFrames = 0
                return nil
            }
            let elapsed = max(0, now - (lastPull ?? now))
            lastPull = now
            carry += elapsed * sampleRate
            let due = Int(carry)
            carry -= Double(due)
            guard due > 0 else {
                return nil
            }
            if ring.available > maxFrames {
                lockedStats.dropped += ring.discard(keeping: primeFrames)
            }
            lockedStats.delivered += due
            if rebuilding {
                return rebuild(due)
            }
            let available = ring.available
            guard available >= due else {
                // Данных не хватило: пачка опоздала больше запаса или окна потерялись. Остаток — тишиной,
                // дальше добираем запас.
                lockedStats.gaps += 1
                rebuilding = true
                var samples = ring.read(frames: available)
                samples += [Float](repeating: 0, count: (due - available) * channelCount)
                lockedStats.inserted += due - available
                underrunFrames = due - available
                return samples
            }
            return ring.read(frames: due)
        }
    }

    public func reset() {
        ring.reset()
        lock.withLock {
            primed = false
            rebuilding = false
            lastPull = nil
            carry = 0
            underrunFrames = 0
            lockedStats = Stats()
        }
    }

    /// Под `lock`: тишина, пока не наберётся запас; источник молчит дольше `stallFrames` — ждём запуска заново.
    private func rebuild(_ due: Int) -> [Float]? {
        if ring.available >= primeFrames {
            rebuilding = false
            underrunFrames = 0
            return ring.read(frames: due)
        }
        lockedStats.inserted += due
        underrunFrames += due
        if underrunFrames >= stallFrames, ring.available == 0 {
            primed = false
            rebuilding = false
            lockedStats.reprimes += 1
            return nil
        }
        return [Float](repeating: 0, count: due * channelCount)
    }
}
