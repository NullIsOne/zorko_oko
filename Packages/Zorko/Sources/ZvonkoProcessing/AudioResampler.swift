@preconcurrency import AVFAudio
import Foundation
import ZorkoCore

/// Моно любой частоты → моно 48 кГц для вывода (`AudioSinkFormat`). 48 кГц проходит без изменений.
/// Не потокобезопасен: живёт на потоке конвейера.
public final class AudioResampler {
    public let inputRate: Double
    public let outputRate: Double

    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat?
    private let outputFormat: AVAudioFormat?

    public init(inputRate: Double, outputRate: Double = AudioSinkFormat.sampleRate) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        guard inputRate != outputRate,
              let input = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1)
        else {
            converter = nil
            inputFormat = nil
            outputFormat = nil
            return
        }
        inputFormat = input
        outputFormat = output
        converter = AVAudioConverter(from: input, to: output)
        // Речь: качество выше среднего, задержка конвертера — доли миллисекунды.
        converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
    }

    public var isPassthrough: Bool { converter == nil }

    /// Пересчитать кусок. Конвертер держит хвост между кусками, поэтому длина выхода может на пару сэмплов
    /// отличаться от `count × outputRate / inputRate`, а в сумме по потоку совпадает.
    public func process(_ mono: [Float]) -> [Float] {
        guard let converter, let inputFormat, let outputFormat, !mono.isEmpty,
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(mono.count))
        else {
            return mono
        }
        input.frameLength = AVAudioFrameCount(mono.count)
        mono.withUnsafeBufferPointer { source in
            if let base = source.baseAddress, let channel = input.floatChannelData?[0] {
                channel.update(from: base, count: mono.count)
            }
        }
        let capacity = AVAudioFrameCount(Double(mono.count) * outputRate / inputRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            return []
        }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let channel = output.floatChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
