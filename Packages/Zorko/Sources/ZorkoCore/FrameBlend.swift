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

    /// Затемнить BGRA-кадр на месте: `amount` 0 — как был, 1 — чёрный (альфа не меняется).
    public static func darken(_ buffer: CVPixelBuffer, amount: Double) {
        let scale = Int16((1 - min(max(amount, 0), 1)) * 256)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer {
            CVPixelBufferUnlockBaseAddress(buffer, [])
        }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return
        }
        var image = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                                  width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
                                  rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        // Матрица по каналам в порядке памяти (B, G, R, A), делитель 256: цвет × scale/256, альфа × 1.
        let matrix: [Int16] = [scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 256]
        vImageMatrixMultiply_ARGB8888(&image, &image, matrix, 256, nil, nil, vImage_Flags(kvImageDoNotTile))
    }
}
