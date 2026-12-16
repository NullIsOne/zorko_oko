import CoreVideo
import ZorkoShared

/// Заглушка, когда хост-приложение не запущено или перестало слать кадры.
final class Placeholder {
    private var cache: [OutputFormat: CVPixelBuffer] = [:]

    func buffer(for format: OutputFormat) -> CVPixelBuffer? {
        if let cached = cache[format] {
            return cached
        }
        let buffer = PlaceholderImage.make(title: "Zorko Oko не запущен",
                                           subtitle: "Откройте приложение Zorko Oko, чтобы включить камеру",
                                           format: format)
        cache[format] = buffer
        return buffer
    }
}
