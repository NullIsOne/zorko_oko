import Accelerate
import CoreVideo

/// Подгоняет кадр источника под выходной формат: кадрирование по центру до нужных пропорций и масштаб.
/// Не потокобезопасен: вызывать с одного потока (или под общей блокировкой).
public final class FrameRenderer: @unchecked Sendable {
    private var pools: [OutputFormat: PixelBufferPool] = [:]

    public init() {}

    public func render(_ source: CVPixelBuffer, to format: OutputFormat) -> CVPixelBuffer? {
        render(source, width: format.width, height: format.height)
    }

    public func render(_ source: CVPixelBuffer, width: Int, height: Int) -> CVPixelBuffer? {
        guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        let sw = CVPixelBufferGetWidth(source), sh = CVPixelBufferGetHeight(source)
        guard let output = pool(width: width, height: height).make() else {
            return nil
        }

        let crop = FrameGeometry.aspectFillCrop(sourceWidth: sw, sourceHeight: sh,
                                                targetWidth: width, targetHeight: height)
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(source),
              let dstBase = CVPixelBufferGetBaseAddress(output) else { return nil }
        let srcRowBytes = CVPixelBufferGetBytesPerRow(source)
        var src = vImage_Buffer(
            data: srcBase + Int(crop.minY) * srcRowBytes + Int(crop.minX) * 4,
            height: vImagePixelCount(crop.height),
            width: vImagePixelCount(crop.width),
            rowBytes: srcRowBytes
        )
        var dst = vImage_Buffer(data: dstBase,
                                height: vImagePixelCount(height),
                                width: vImagePixelCount(width),
                                rowBytes: CVPixelBufferGetBytesPerRow(output))
        let error: vImage_Error = if Int(crop.width) == width, Int(crop.height) == height {
            vImageCopyBuffer(&src, &dst, 4, vImage_Flags(kvImageDoNotTile))
        } else {
            vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageDoNotTile))
        }
        return error == kvImageNoError ? output : nil
    }
}

// MARK: - Private

private extension FrameRenderer {
    func pool(width: Int, height: Int) -> PixelBufferPool {
        if let format = OutputFormat.allCases.first(where: { $0.width == width && $0.height == height }) {
            if let p = pools[format] {
                return p
            }
            let p = PixelBufferPool(width: width, height: height)
            pools[format] = p
            return p
        }
        return PixelBufferPool(width: width, height: height)
    }
}
