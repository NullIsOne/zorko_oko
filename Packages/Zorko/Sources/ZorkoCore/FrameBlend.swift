import Accelerate
import CoreVideo

/// Смешивание двух BGRA-кадров одного размера (плавный переход). `amount` 0 — первый, 1 — второй.
public enum FrameBlend {
    public static func mix(_ first: CVPixelBuffer, _ second: CVPixelBuffer, amount: Double) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(first), height = CVPixelBufferGetHeight(first)
        guard CVPixelBufferGetWidth(second) == width, CVPixelBufferGetHeight(second) == height,
              let output = PixelBufferPool(width: width, height: height).make()
        else {
            return nil
        }
        CVPixelBufferLockBaseAddress(first, .readOnly)
        CVPixelBufferLockBaseAddress(second, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(second, .readOnly)
            CVPixelBufferUnlockBaseAddress(first, .readOnly)
        }
        guard let firstBase = CVPixelBufferGetBaseAddress(first), let secondBase = CVPixelBufferGetBaseAddress(second),
              let outputBase = CVPixelBufferGetBaseAddress(output)
        else {
            return nil
        }
        func buffer(_ base: UnsafeMutableRawPointer, _ pixelBuffer: CVPixelBuffer) -> vImage_Buffer {
            vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width),
                          rowBytes: CVPixelBufferGetBytesPerRow(pixelBuffer))
        }
        var top = buffer(secondBase, second), bottom = buffer(firstBase, first), destination = buffer(outputBase, output)
        let alpha = Pixel_8(min(max(amount, 0), 1) * 255)
        // Кадры непрозрачные: смешивание с постоянной альфой — линейная смесь.
        let error = vImagePremultipliedConstAlphaBlend_ARGB8888(&top, alpha, &bottom, &destination, vImage_Flags(kvImageDoNotTile))
        return error == kvImageNoError ? output : nil
    }
}
