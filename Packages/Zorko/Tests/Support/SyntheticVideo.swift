@preconcurrency import AVFoundation
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import ZorkoCore

/// Синтетические ролики и картинки для тестов заглушки: файлы во временной папке, без камеры и без звука.
public enum SyntheticVideo {
    public struct WriteError: Error {}

    /// Ролик Motion JPEG `size`: кадр `index` залит серым `gray(index)`, `fps` кадров в секунду. Кодек
    /// программный: на виртуальных машинах CI нет аппаратного H.264, и запись или чтение там зависали.
    /// Пишется на своём потоке с ограничением по времени (`offPool`).
    public static func write(to url: URL, frames: Int, fps: Int32, width: Int = 320, height: Int = 240,
                             gray: @escaping @Sendable (Int) -> UInt8) async throws {
        try await offPool("запись ролика \(url.lastPathComponent)") {
            try writeBlocking(to: url, frames: frames, fps: fps, size: (width, height), gray: gray)
        }
    }

    /// PNG из BGRA-кадра.
    public static func writePNG(_ buffer: CVPixelBuffer, to url: URL) throws {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw WriteError()
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw WriteError()
        }
    }
}

// MARK: - Private

private extension SyntheticVideo {
    static func writeBlocking(to url: URL, frames: Int, fps: Int32, size: (width: Int, height: Int),
                              gray: (Int) -> UInt8) throws {
        let (width, height) = size
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else {
            throw WriteError()
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? WriteError()
        }
        writer.startSession(atSourceTime: .zero)
        for index in 0 ..< frames {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw writer.error ?? WriteError()
                }
                usleep(1000)
            }
            let level = gray(index)
            let buffer = try SyntheticFrames.make(width: width, height: height) { _, _ in (level, level, level) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps)) else {
                throw writer.error ?? WriteError()
            }
        }
        input.markAsFinished()
        // Конец сессии — у последнего кадра своя длительность, круг ровно `frames / fps`.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: fps))
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else {
            throw writer.error ?? WriteError()
        }
    }
}
