import Accelerate
import CoreAudio
import Foundation
import ZorkoCore

/// Мост из потока реального времени Core Audio в обычный поток. Колбэк устройства (`receive`) только копирует
/// звук в заранее выделенное кольцо и будит рабочий поток; куски `AudioChunk` (с выделением памяти) собирает
/// рабочий поток. Так поток звука не блокируется и не выделяет память, а задержка — время пробуждения потока.
/// Подойдёт и для Kinect (шаг 5).
public final class RealtimeAudioCapture: @unchecked Sendable {
    public let channelCount: Int
    public let sampleRate: Double

    private let ring: AudioRingBuffer
    private let scratch: UnsafeMutablePointer<Float>
    private let scratchFrames: Int
    private let wake = DispatchSemaphore(value: 0)
    private let onChunk: @Sendable (AudioChunk) -> Void
    private let lock = NSLock()
    private var stopped = false

    /// `onChunk` — на рабочем потоке, кусками не длиннее ~`maxChunk` с.
    public init(channelCount: Int, sampleRate: Double, maxChunk: TimeInterval = 0.02,
                onChunk: @escaping @Sendable (AudioChunk) -> Void) {
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.onChunk = onChunk
        // Секунда запаса: рабочий поток может на миг отстать.
        ring = AudioRingBuffer(capacity: max(4096, Int(sampleRate)), channelCount: channelCount)
        scratchFrames = 8192
        scratch = .allocate(capacity: scratchFrames * channelCount)
        let chunkFrames = max(64, Int(sampleRate * maxChunk))
        let thread = Thread { [weak self] in
            self?.drainLoop(chunkFrames: chunkFrames)
        }
        thread.name = "zvonko.capture"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit {
        scratch.deallocate()
    }

    /// Поток реального времени: чередовать каналы и положить в кольцо. Без выделения памяти и ожиданий.
    public func receive(_ bufferList: UnsafePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        var offset = 0
        while offset < frames {
            let count = min(frames - offset, scratchFrames)
            if buffers.count == 1 {
                // Уже чередуются (или моно).
                guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                    return
                }
                let channels = max(1, Int(buffers[0].mNumberChannels))
                ring.write(data + offset * channels, frames: count)
            } else {
                var zero: Float = 0
                for channel in 0 ..< min(buffers.count, channelCount) {
                    guard let data = buffers[channel].mData?.assumingMemoryBound(to: Float.self) else {
                        continue
                    }
                    vDSP_vsadd(data + offset, 1, &zero, scratch + channel, vDSP_Stride(channelCount), vDSP_Length(count))
                }
                ring.write(scratch, frames: count)
            }
            offset += count
        }
        wake.signal()
    }

    /// Уже чередующиеся кадры (`channelCount` каналов) — с потока устройства, без выделения памяти.
    public func receive(interleaved samples: UnsafePointer<Float>, frames: Int) {
        ring.write(samples, frames: frames)
        wake.signal()
    }

    /// Остановить рабочий поток. После этого `receive` ничего не делает полезного.
    public func stop() {
        lock.withLock { stopped = true }
        wake.signal()
    }
}

// MARK: - Private

private extension RealtimeAudioCapture {
    var isStopped: Bool { lock.withLock { stopped } }

    func drainLoop(chunkFrames: Int) {
        while !isStopped {
            _ = wake.wait(timeout: .now() + 0.1)
            while !isStopped {
                let frames = min(ring.available, chunkFrames)
                guard frames > 0 else {
                    break
                }
                let samples = ring.read(frames: frames)
                onChunk(AudioChunk(samples: samples, channelCount: channelCount, sampleRate: sampleRate))
            }
        }
    }
}
