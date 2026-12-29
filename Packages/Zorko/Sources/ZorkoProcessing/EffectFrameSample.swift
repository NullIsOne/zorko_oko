import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZorkoCore

/// «Кадр-образец» для офлайн-проверки эффектов: папка с кадром, маской и глубиной. В кадре лицо — хранится вне
/// репозитория.
public enum EffectFrameSample {
    enum SampleError: LocalizedError {
        case image

        var errorDescription: String? { "Картинка кадра-образца не записалась или не читается" }
    }

    private struct Info: Codable {
        var version = 1
        var sourceHasDepth: Bool
        var isInfrared: Bool
        var depthWidth: Int?
        var depthHeight: Int?
    }

    private static let infoName = "sample.json"
    private static let frameName = "frame.png"
    private static let maskName = "mask.png"
    /// Миллиметры, UInt16 little-endian по строкам.
    private static let depthName = "depth.u16"

    /// Сохранить снимок в новую папку внутри `folder`.
    @discardableResult
    public static func save(_ captured: CapturedFrame, to folder: URL, date: Date = Date()) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("effect-frame-\(formatter.string(from: date))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let frame = captured.frame
        try write(frame.pixelBuffer, isMask: false, to: url.appendingPathComponent(frameName))
        if let mask = frame.personMask {
            try write(mask, isMask: true, to: url.appendingPathComponent(maskName))
        }
        if let depth = frame.depth {
            try depth.millimeters.map(\.littleEndian).withUnsafeBytes { Data($0) }
                .write(to: url.appendingPathComponent(depthName))
        }
        let info = Info(sourceHasDepth: captured.configuration.sourceHasDepth, isInfrared: captured.configuration.isInfrared,
                        depthWidth: frame.depth?.width, depthHeight: frame.depth?.height)
        try JSONEncoder().encode(info).write(to: url.appendingPathComponent(infoName))
        return url
    }

    public static func load(_ url: URL) throws -> CapturedFrame {
        let info = try JSONDecoder().decode(Info.self, from: try Data(contentsOf: url.appendingPathComponent(infoName)))
        var frame = VideoFrame(pixelBuffer: try read(url.appendingPathComponent(frameName), isMask: false))
        let mask = url.appendingPathComponent(maskName)
        if FileManager.default.fileExists(atPath: mask.path) {
            frame.personMask = try read(mask, isMask: true)
        }
        if let width = info.depthWidth, let height = info.depthHeight {
            let data = try Data(contentsOf: url.appendingPathComponent(depthName))
            guard width > 0, height > 0, data.count == width * height * 2 else {
                throw SampleError.image
            }
            let values = [UInt16](unsafeUninitializedCapacity: width * height) { output, count in
                data.copyBytes(to: UnsafeMutableRawBufferPointer(output))
                count = width * height
            }
            frame.depth = DepthFrame(width: width, height: height, millimeters: values.map(UInt16.init(littleEndian:)))
        }
        return CapturedFrame(frame: frame, configuration: EffectsConfiguration(sourceHasDepth: info.sourceHasDepth,
                                                                               isInfrared: info.isInfrared))
    }
}

// MARK: - Private

private extension EffectFrameSample {
    static func bitmapInfo(isMask: Bool) -> UInt32 {
        isMask ? CGImageAlphaInfo.none.rawValue
            : CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    }

    static func write(_ buffer: CVPixelBuffer, isMask: Bool, to url: URL) throws {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let space = isMask ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) : CGColorSpace(name: CGColorSpace.sRGB)
        guard let space, let base = CVPixelBufferGetBaseAddress(buffer),
              let image = CGContext(data: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                    bitmapInfo: bitmapInfo(isMask: isMask))?.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw SampleError.image
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw SampleError.image
        }
    }

    /// Рисуется в пространстве самой картинки, поэтому значения пикселей не меняются.
    static func read(_ url: URL, isMask: Bool) throws -> CVPixelBuffer {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let space = image.colorSpace,
              let buffer = isMask ? Mask8(width: image.width, height: image.height).pixelBuffer()
              : PixelBufferPool(width: image.width, height: image.height).make()
        else {
            throw SampleError.image
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                      bitmapInfo: bitmapInfo(isMask: isMask))
        else {
            throw SampleError.image
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}
