import Accelerate
import CoreVideo
import ZorkoCore

/// Маска 8 бит на процессоре: 255 — человек, 0 — фон. Операции только через vImage и vDSP: в отладочной
/// сборке циклы на Swift по 640×480 тормозят (урок 0.1 и 0.2).
public struct Mask8: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height, "размер маски не совпадает с массивом")
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public init(width: Int, height: Int, value: UInt8 = 0) {
        self.init(width: width, height: height, bytes: [UInt8](repeating: value, count: width * height))
    }

    /// Маска из значений 0…255 (лишнее обрезается, дробное округляется).
    public init(width: Int, height: Int, floats: [Float]) {
        self.init(width: width, height: height, bytes: VectorConvert.bytes(floats))
    }

    /// Значения 0…255 как Float — для векторной арифметики vDSP.
    public var floats: [Float] {
        VectorConvert.floats(bytes)
    }

    /// Маска из OneComponent8-буфера (например, от Vision).
    public init(buffer: CVPixelBuffer) {
        self.init(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                  bytes: MaskBuffers.bytes(of: buffer))
    }

    public subscript(x: Int, y: Int) -> UInt8 {
        bytes[y * width + x]
    }

    public func pixelBuffer() -> CVPixelBuffer? {
        MaskBuffers.make(width: width, height: height, bytes: bytes)
    }

    /// Масштаб до другого размера (сглаживающий).
    public func scaled(width newWidth: Int, height newHeight: Int) -> Mask8 {
        guard newWidth != width || newHeight != height else {
            return self
        }
        return transformed(toWidth: newWidth, height: newHeight) { src, dst in
            vImageScale_Planar8(src, dst, nil, vImage_Flags(kvImageDoNotTile))
        }
    }

    /// Расширение: максимум в окне `size`×`size` (нечётный размер).
    public func dilated(_ size: Int) -> Mask8 {
        apply { src, dst in
            vImageMax_Planar8(src, dst, nil, 0, 0, vImagePixelCount(size), vImagePixelCount(size),
                              vImage_Flags(kvImageDoNotTile))
        }
    }

    /// Сужение: минимум в окне `size`×`size` (нечётный размер).
    public func eroded(_ size: Int) -> Mask8 {
        apply { src, dst in
            vImageMin_Planar8(src, dst, nil, 0, 0, vImagePixelCount(size), vImagePixelCount(size),
                              vImage_Flags(kvImageDoNotTile))
        }
    }

    /// Среднее в окне `size`×`size` (нечётный размер), края продолжаются.
    public func boxBlurred(_ size: Int) -> Mask8 {
        apply { src, dst in
            vImageBoxConvolve_Planar8(src, dst, nil, 0, 0, UInt32(size), UInt32(size), 0,
                                      vImage_Flags(kvImageEdgeExtend | kvImageDoNotTile))
        }
    }
}

// MARK: - Private

private extension Mask8 {
    func apply(_ body: (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>) -> vImage_Error) -> Mask8 {
        transformed(toWidth: width, height: height, body)
    }

    /// Результат vImage в новый массив без обнуления и без копии исходного: `Array(repeating:)` и копии массивов
    /// в отладочной сборке идут поэлементно и были главным потребителем CPU маски (сэмплинг 17.12).
    func transformed(toWidth newWidth: Int, height newHeight: Int,
                     _ body: (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>) -> vImage_Error) -> Mask8 {
        let resultBytes = bytes.withUnsafeBufferPointer { source in
            [UInt8](unsafeUninitializedCapacity: newWidth * newHeight) { destination, count in
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress),
                                        height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var dst = vImage_Buffer(data: destination.baseAddress, height: vImagePixelCount(newHeight),
                                        width: vImagePixelCount(newWidth), rowBytes: newWidth)
                _ = body(&src, &dst)
                count = newWidth * newHeight
            }
        }
        return Mask8(width: newWidth, height: newHeight, bytes: resultBytes)
    }
}
