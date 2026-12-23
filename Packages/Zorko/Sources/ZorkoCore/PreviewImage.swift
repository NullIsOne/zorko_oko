import Accelerate
import CoreGraphics
import CoreVideo

/// Превью для панели: уменьшенная копия BGRA-кадра в своей памяти.
/// Не обёртка над IOSurface-буфером: тот же буфер уходит в камеру и переиспользуется пулом,
/// пока панель рисует превью.
public enum PreviewImage {
    /// `mirrored` — отразить по горизонтали (зеркальное превью: себя человек привык видеть в зеркале);
    /// `overlay` — дорисовать поверх уже отражённой картинки (реакции в зеркальном превью: надписи не зеркалятся).
    public static func make(from buffer: CVPixelBuffer, width: Int, height: Int, mirrored: Bool = false,
                            overlay: ((CGContext) -> Void)? = nil) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ),
              let destination = context.data
        else {
            return nil
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        var src = vImage_Buffer(data: source,
                                height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                                width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
                                rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        var dst = vImage_Buffer(data: destination, height: vImagePixelCount(height),
                                width: vImagePixelCount(width), rowBytes: context.bytesPerRow)
        guard vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else {
            return nil
        }
        if mirrored, vImageHorizontalReflect_ARGB8888(&dst, &dst, vImage_Flags(kvImageDoNotTile)) != kvImageNoError {
            return nil
        }
        overlay?(context)
        return context.makeImage()
    }
}
