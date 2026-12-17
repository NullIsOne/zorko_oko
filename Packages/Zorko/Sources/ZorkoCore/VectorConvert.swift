import Accelerate

/// Преобразования целых в Float и обратно прямыми вызовами vDSP.
///
/// Обёртки `vDSP.integerToFloatingPoint` и `vDSP.floatingPointToInteger` в отладочной сборке занимали
/// 8–16 мс на кадр 640×480 каждая (замер 17.12), прямые `vDSP_vflt*` / `vDSP_vfixru8` — около 0,5 мс.
public enum VectorConvert {
    public static func floats(_ values: [UInt8]) -> [Float] {
        [Float](unsafeUninitializedCapacity: values.count) { buffer, count in
            if let base = buffer.baseAddress {
                vDSP_vfltu8(values, 1, base, 1, vDSP_Length(values.count))
            }
            count = values.count
        }
    }

    public static func floats(_ values: [UInt16]) -> [Float] {
        [Float](unsafeUninitializedCapacity: values.count) { buffer, count in
            if let base = buffer.baseAddress {
                vDSP_vfltu16(values, 1, base, 1, vDSP_Length(values.count))
            }
            count = values.count
        }
    }

    /// Каждый `step`-й пиксель каждой `step`-й строки (без усреднения: 0 — «нет данных» — не должен
    /// смешиваться с соседями). Результат — `(width / step) × (height / step)`.
    public static func floats(_ values: [UInt16], width: Int, height: Int, step: Int) -> [Float] {
        guard step > 1 else {
            return floats(values)
        }
        let outWidth = width / step, outHeight = height / step
        return [Float](unsafeUninitializedCapacity: outWidth * outHeight) { buffer, count in
            values.withUnsafeBufferPointer { source in
                guard let base = buffer.baseAddress, let sourceBase = source.baseAddress else {
                    return
                }
                for y in 0 ..< outHeight {
                    vDSP_vfltu16(sourceBase + y * step * width, vDSP_Stride(step), base + y * outWidth, 1,
                                 vDSP_Length(outWidth))
                }
            }
            count = outWidth * outHeight
        }
    }

    /// Значения обрезаются до 0…255 и округляются до ближайшего целого.
    public static func bytes(_ values: [Float]) -> [UInt8] {
        let clipped = vDSP.clip(values, to: 0 ... 255)
        return [UInt8](unsafeUninitializedCapacity: clipped.count) { buffer, count in
            if let base = buffer.baseAddress {
                vDSP_vfixru8(clipped, 1, base, 1, vDSP_Length(clipped.count))
            }
            count = clipped.count
        }
    }
}
