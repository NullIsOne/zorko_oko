import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal
import ZorkoCore

/// Эффект кадра на Core Image. `mask` — растушёванная маска людей (красный канал: 1 — человек) размера кадра.
public protocol Effect {
    func apply(to image: CIImage, mask: CIImage) -> CIImage
}

/// Размытие, замена или удаление фона по маске.
public struct BackgroundEffect: Effect {
    let background: EffectSettings.Background
    let settings: EffectSettings
    let images: BackgroundImages

    public func apply(to image: CIImage, mask: CIImage) -> CIImage {
        let extent = image.extent
        let backdrop: CIImage
        switch background {
        case .off:
            return image
        case .blur:
            backdrop = image.clampedToExtent().applyingGaussianBlur(sigma: settings.blurRadius).cropped(to: extent)
        case .replace:
            backdrop = images.image(for: settings.replacement, extent: extent)
        case .remove:
            let color = settings.removeColor
            backdrop = CIImage(color: CIColor(red: color.red, green: color.green, blue: color.blue)).cropped(to: extent)
        }
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = image
        blend.backgroundImage = backdrop
        blend.maskImage = mask
        return blend.outputImage?.cropped(to: extent) ?? image
    }
}

/// Обработка кадра: маска (глубина, гибрид или Vision) → эффекты → новый буфер в разрешении источника.
/// Растяжение до выхода делает `FrameRenderer` после. Работает на одном потоке обработки конвейера.
public final class EffectProcessor: @unchecked Sendable {
    /// Время шагов последнего кадра, с.
    public struct StageTimes: Equatable, Sendable {
        /// Маска на процессоре (глубина, гибрид, сглаживание) и её буфер.
        public var mask: TimeInterval = 0
        /// Сборка эффекта Core Image и рендер на GPU до готового буфера.
        public var composite: TimeInterval = 0
    }

    /// Растушёвка края маски, пиксели кадра 640×480.
    static let featherSigma: Double = 1.5

    /// Время шагов последнего обработанного кадра (для замеров в журнале).
    public private(set) var lastTimes = StageTimes()

    private let context: CIContext
    private let smoother = MaskSmoother()
    private let images = BackgroundImages()
    private var pools: [Int: PixelBufferPool] = [:]
    private var maskPool: MaskBufferPool?

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        // Без управления цветом: пиксели человека проходят без изменений, а кадру не нужны лишние преобразования.
        let options: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                               .cacheIntermediates: false]
        if let device {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    /// nil — эффекты выключены, кадр идёт как есть.
    public func process(_ frame: VideoFrame, configuration: EffectsConfiguration) -> CVPixelBuffer? {
        guard configuration.isActive else {
            smoother.reset()
            lastTimes = StageTimes()
            return nil
        }
        let started = ProcessInfo.processInfo.systemUptime
        let image = CIImage(cvPixelBuffer: frame.pixelBuffer)
        let mask = maskImage(for: frame, configuration: configuration, extent: image.extent)
        let maskReady = ProcessInfo.processInfo.systemUptime
        let effect = BackgroundEffect(background: configuration.settings.effectiveBackground,
                                      settings: configuration.settings, images: images)
        let output = effect.apply(to: image, mask: mask)
        guard let buffer = pool(width: frame.width, height: frame.height).make() else {
            return nil
        }
        context.render(output, to: buffer, bounds: image.extent, colorSpace: nil)
        let now = ProcessInfo.processInfo.systemUptime
        lastTimes = StageTimes(mask: maskReady - started, composite: now - maskReady)
        return buffer
    }

    /// Маска человека на процессоре для Kinect: порог глубины, края от Vision, сглаживание во времени.
    /// nil — глубины в кадре нет (поток ещё не пошёл).
    func depthPersonMask(for frame: VideoFrame, configuration: EffectsConfiguration) -> Mask8? {
        guard let depth = frame.depth else {
            return nil
        }
        var mask = DepthMask.make(depth: depth, thresholdMillimeters: Int(configuration.settings.depthThreshold * 10))
        if !configuration.isInfrared, let vision = frame.personMask {
            mask = HybridMask.combine(depth: mask, vision: Mask8(buffer: vision))
        }
        return smoother.smooth(mask)
    }
}

// MARK: - Private

private extension EffectProcessor {
    /// Маски нет (глубина или Vision ещё не готовы) — весь кадр считается фоном: лучше на миг спрятать
    /// человека, чем показать то, что пользователь хотел скрыть.
    func maskImage(for frame: VideoFrame, configuration: EffectsConfiguration, extent: CGRect) -> CIImage {
        let buffer: CVPixelBuffer? = if configuration.sourceHasDepth {
            depthPersonMask(for: frame, configuration: configuration).flatMap(maskBuffer)
        } else {
            frame.personMask
        }
        guard let buffer else {
            return CIImage(color: .black).cropped(to: extent)
        }
        let raw = CIImage(cvPixelBuffer: buffer)
        let scaled = raw.transformed(by: CGAffineTransform(scaleX: extent.width / raw.extent.width,
                                                           y: extent.height / raw.extent.height))
        return scaled.clampedToExtent().applyingGaussianBlur(sigma: Self.featherSigma).cropped(to: extent)
    }

    func maskBuffer(_ mask: Mask8) -> CVPixelBuffer? {
        if maskPool?.width != mask.width || maskPool?.height != mask.height {
            maskPool = MaskBufferPool(width: mask.width, height: mask.height)
        }
        return maskPool?.make(bytes: mask.bytes)
    }

    func pool(width: Int, height: Int) -> PixelBufferPool {
        let key = width << 16 | height
        if let pool = pools[key] {
            return pool
        }
        let pool = PixelBufferPool(width: width, height: height)
        pools[key] = pool
        return pool
    }
}

/// Картинки для замены фона: встроенные градиенты и своя картинка, подогнанные под кадр (заполнение по центру).
public final class BackgroundImages: @unchecked Sendable {
    private struct Key: Hashable {
        let replacement: EffectSettings.Replacement
        let width: Int
        let height: Int
    }

    private var cache: [Key: CIImage] = [:]

    public init() {}

    public func image(for replacement: EffectSettings.Replacement, extent: CGRect) -> CIImage {
        let key = Key(replacement: replacement, width: Int(extent.width), height: Int(extent.height))
        if let cached = cache[key] {
            return cached
        }
        let image = make(replacement, extent: extent)
        cache = [key: image]
        return image
    }
}

// MARK: - Private

private extension BackgroundImages {
    func make(_ replacement: EffectSettings.Replacement, extent: CGRect) -> CIImage {
        switch replacement {
        case .builtIn(let builtIn):
            return gradient(builtIn, extent: extent)
        case .file(let path):
            guard let image = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true])
            else {
                return gradient(.dusk, extent: extent)
            }
            return aspectFill(image, extent: extent)
        }
    }

    func gradient(_ builtIn: EffectSettings.BuiltInBackground, extent: CGRect) -> CIImage {
        let (top, bottom): (CIColor, CIColor) = switch builtIn {
        case .dusk: (CIColor(red: 0.16, green: 0.12, blue: 0.32), CIColor(red: 0.86, green: 0.48, blue: 0.34))
        case .sea: (CIColor(red: 0.05, green: 0.22, blue: 0.38), CIColor(red: 0.42, green: 0.74, blue: 0.78))
        }
        let filter = CIFilter.linearGradient()
        filter.point0 = CGPoint(x: extent.midX, y: extent.maxY)
        filter.point1 = CGPoint(x: extent.midX, y: extent.minY)
        filter.color0 = top
        filter.color1 = bottom
        return (filter.outputImage ?? CIImage(color: bottom)).cropped(to: extent)
    }

    func aspectFill(_ image: CIImage, extent: CGRect) -> CIImage {
        let scale = max(extent.width / image.extent.width, extent.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = extent.midX - scaled.extent.midX, dy = extent.midY - scaled.extent.midY
        return scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: extent)
    }
}
