import Accelerate

/// Преобразования сырых кадров Kinect в BGRA. Через vImage: преобразование идёт прямо в потоке
/// событий USB, и цикл на Swift в отладочной сборке отнимал половину кадров. `kvImageDoNotTile`: кадр 640×480
/// мал, а раздача по потокам стоила дороже самой работы (рабочие потоки крутились в ожидании, ~5 % ядра).
public enum PixelConvert {
    /// RGB24 (как отдаёт FREENECT_VIDEO_RGB) → BGRA.
    public static func rgb24ToBGRA(source: UnsafeRawPointer, width: Int, height: Int,
                                   destination: UnsafeMutableRawPointer, destinationBytesPerRow: Int) {
        var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: vImagePixelCount(height),
                                width: vImagePixelCount(width), rowBytes: width * 3)
        var dst = vImage_Buffer(data: destination, height: vImagePixelCount(height),
                                width: vImagePixelCount(width), rowBytes: destinationBytesPerRow)
        vImageConvert_RGB888toBGRA8888(&src, nil, 255, &dst, false, vImage_Flags(kvImageDoNotTile))
    }

    /// Серый 8 бит (FREENECT_VIDEO_IR_8BIT) → BGRA. Берутся первые `rows` строк:
    /// ИК 640×488 обрезается до 640×480.
    public static func gray8ToBGRA(source: UnsafeRawPointer, width: Int, rows: Int,
                                   destination: UnsafeMutableRawPointer, destinationBytesPerRow: Int) {
        var gray = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: vImagePixelCount(rows),
                                 width: vImagePixelCount(width), rowBytes: width)
        var dst = vImage_Buffer(data: destination, height: vImagePixelCount(rows),
                                width: vImagePixelCount(width), rowBytes: destinationBytesPerRow)
        vImageConvert_Planar8ToBGRX8888(&gray, &gray, &gray, 255, &dst, vImage_Flags(kvImageDoNotTile))
    }
}
