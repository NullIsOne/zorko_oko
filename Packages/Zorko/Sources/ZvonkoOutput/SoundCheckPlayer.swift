import AVFoundation
import Foundation
import ZorkoCore

/// Проигрывает запись «Проверить звук» в устройство вывода Mac по умолчанию.
public protocol SoundCheckPlaying: AnyObject, Sendable {
    /// Моно 48 кГц. `onFinish` — на любом потоке, когда запись доиграла или остановлена.
    func play(_ samples: [Float], onFinish: @escaping @Sendable () -> Void) throws
    func stop()
}

/// Через `AVAudioEngine`: его выход — системное устройство вывода по умолчанию (колонки, наушники).
/// Наш процесс исключён из записи системного звука для эхоподавления, так что проигрывание туда не попадает.
public final class SoundCheckPlayer: SoundCheckPlaying, @unchecked Sendable {
    private let lock = NSLock()
    // Под `lock`.
    private var engine: AVAudioEngine?

    public init() {}

    deinit {
        stop()
    }

    public func play(_ samples: [Float], onFinish: @escaping @Sendable () -> Void) throws {
        stop()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: AudioSinkFormat.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else {
            throw PlayerError.format
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in onFinish() }
        node.play()
        lock.withLock { self.engine = engine }
    }

    public func stop() {
        let engine = lock.withLock {
            let current = self.engine
            self.engine = nil
            return current
        }
        engine?.stop()
    }

    enum PlayerError: Error {
        case format
    }
}
