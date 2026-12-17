import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal
import ZorkoCore

/// Эффект кадра на Core Image. `mask` — растушёванная маска людей (красный канал: 1 — человек) размера кадра;
/// nil — эффекту маска не нужна.
public protocol Effect {
    func apply(to image: CIImage, mask: CIImage?) -> CIImage
}

/// Всё, что делается по маске человека: фон (размытие, замена, удаление) и приватность человека
/// (силуэт с контуром, стилизация). Без маски кадр не меняется.
public struct PersonEffect: Effect {
    /// Толщина контура силуэта, пиксели кадра 640×480.
    static let contourRadius: Float = 2

    let settings: EffectSettings
    let images: BackgroundImages

    public func apply(to image: CIImage, mask: CIImage?) -> CIImage {
        guard let mask else {
            return image
        }
        let extent = image.extent
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = personLayer(image)
        blend.backgroundImage = backdrop(image)
        blend.maskImage = mask
        let composed = blend.outputImage?.cropped(to: extent) ?? image
        guard settings.privacy == .silhouette else {
            return composed
        }
        return withContour(composed, mask: mask)
    }
}

// MARK: - Private

private extension PersonEffect {
    func backdrop(_ image: CIImage) -> CIImage {
        let extent = image.extent
        switch settings.effectiveBackground {
        case .off:
            return image
        case .blur:
            return image.clampedToExtent().applyingGaussianBlur(sigma: settings.blurRadius).cropped(to: extent)
        case .replace:
            return images.image(for: settings.replacement, extent: extent)
        case .remove:
            return Self.solid(settings.removeColor, extent: extent)
        }
    }

    func personLayer(_ image: CIImage) -> CIImage {
        switch settings.privacy {
        case .off, .hologram:
            return image
        case .silhouette:
            return Self.solid(settings.silhouetteColor, extent: image.extent)
        case .stylized:
            let posterize = CIFilter.colorPosterize()
            posterize.inputImage = image
            posterize.levels = 5
            let comic = CIFilter.comicEffect()
            comic.inputImage = posterize.outputImage ?? image
            return (comic.outputImage ?? image).cropped(to: image.extent)
        }
    }

    /// Светлый контур по краю маски: расширение маски минус сужение.
    func withContour(_ image: CIImage, mask: CIImage) -> CIImage {
        let extent = image.extent
        let outer = CIFilter.morphologyMaximum()
        outer.inputImage = mask.clampedToExtent()
        outer.radius = Self.contourRadius
        let inner = CIFilter.morphologyMinimum()
        inner.inputImage = mask.clampedToExtent()
        inner.radius = Self.contourRadius
        let difference = CIFilter.differenceBlendMode()
        difference.inputImage = outer.outputImage
        difference.backgroundImage = inner.outputImage
        guard let edge = difference.outputImage?.cropped(to: extent) else {
            return image
        }
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        blend.backgroundImage = image
        blend.maskImage = edge
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    static func solid(_ color: EffectSettings.RGB, extent: CGRect) -> CIImage {
        CIImage(color: CIColor(red: color.red, green: color.green, blue: color.blue)).cropped(to: extent)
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

    /// Суммарное время шагов маски глубины и число масок — для журнала конвейера.
    public struct MaskTimings: Equatable, Sendable {
        public var masks = 0
        public var threshold: TimeInterval = 0
        public var holes: TimeInterval = 0
        public var morphology: TimeInterval = 0
        public var hybrid: TimeInterval = 0
        public var smooth: TimeInterval = 0
    }

    /// Растушёвка края маски, пиксели кадра 640×480.
    static let featherSigma: Double = 1.5
    /// Маску глубины считаем вдвое меньше кадра (640×480 → 320×240): вчетверо быстрее, а края всё равно
    /// растушёвываются при растяжении.
    static let maskDownsample = 2

    /// Время шагов последнего обработанного кадра (для замеров в журнале).
    public private(set) var lastTimes = StageTimes()

    private let context: CIContext
    private let smoother = MaskSmoother()
    private let nightLevels = NightLevels()
    private let hologram: HologramRenderer?
    private let images = BackgroundImages()
    private var pools: [Int: PixelBufferPool] = [:]
    private var maskPool: MaskBufferPool?
    /// Маска глубины на своей очереди (в приложении): кадр не ждёт маску, а берёт последнюю готовую.
    private let maskQueue: DispatchQueue?
    private let maskLock = NSLock()
    // Под `maskLock`.
    private var latestMask: Mask8?
    private var maskBusy = false
    private var maskGeneration = 0
    private var maskTimings = MaskTimings()
    // Только на потоке обработки.
    /// Есть ли что сбрасывать: маска или сглаживание после прошлого кадра с эффектом.
    private var maskInUse = false
    /// Источник маски прошлого кадра: при смене (Kinect ↔ вебка, цвет ↔ ИК) старая маска не годится.
    private var lastMaskSource: MaskSource?

    /// `asyncMask` — считать маску глубины на отдельной очереди и не держать ею кадр (так в приложении;
    /// в тестах маска считается сразу, чтобы результат был предсказуем).
    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), asyncMask: Bool = false) {
        hologram = HologramRenderer(device: device)
        maskQueue = asyncMask ? DispatchQueue(label: "zorko.effects.mask", qos: .userInteractive) : nil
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
        let maskSource = MaskSource(hasDepth: configuration.sourceHasDepth, isInfrared: configuration.isInfrared)
        if maskSource != lastMaskSource {
            lastMaskSource = maskSource
            resetMask()
        }
        guard configuration.isActive else {
            resetMask()
            nightLevels.reset()
            lastTimes = StageTimes()
            return nil
        }
        let started = ProcessInfo.processInfo.systemUptime
        let image = CIImage(cvPixelBuffer: frame.pixelBuffer)
        if configuration.isHologramActive {
            return renderHologram(frame, configuration: configuration, extent: image.extent, started: started)
        }
        var output = image
        if configuration.isNightActive {
            let levels = nightLevels.update(from: frame.pixelBuffer)
            output = NightEffect(levels: levels, tint: configuration.settings.nightTint).apply(to: output, mask: nil)
        } else {
            nightLevels.reset()
        }
        let mask = configuration.settings.needsPersonMask
            ? maskImage(for: frame, configuration: configuration, extent: image.extent)
            : nil
        let maskReady = ProcessInfo.processInfo.systemUptime
        output = PersonEffect(settings: configuration.settings, images: images).apply(to: output, mask: mask)
        guard let buffer = pool(width: frame.width, height: frame.height).make() else {
            return nil
        }
        context.render(output, to: buffer, bounds: image.extent, colorSpace: nil)
        let now = ProcessInfo.processInfo.systemUptime
        lastTimes = StageTimes(mask: maskReady - started, composite: now - maskReady)
        return buffer
    }

    /// Дождаться маски, которая сейчас считается (для тестов).
    func waitForMask() {
        maskQueue?.sync {}
    }

    /// Время шагов маски с прошлого вызова (журнал конвейера раз в 5 с), счётчики обнуляются.
    public func takeMaskTimings() -> MaskTimings {
        maskLock.withLock {
            defer { maskTimings = MaskTimings() }
            return maskTimings
        }
    }

    /// Маска человека на процессоре для Kinect: порог глубины, края от Vision, сглаживание во времени.
    /// Кадр 640×480 и больше — маска вдвое меньше. nil — глубины в кадре нет (поток ещё не пошёл).
    func depthPersonMask(for frame: VideoFrame, configuration: EffectsConfiguration) -> Mask8? {
        guard let depth = frame.depth else {
            return nil
        }
        let downsample = depth.width >= 640 ? Self.maskDownsample : 1
        var (mask, timings) = DepthMask.makeTimed(depth: depth,
                                                  thresholdMillimeters: Int(configuration.settings.depthThreshold * 10),
                                                  downsample: downsample)
        var stopwatch = Stopwatch()
        if !configuration.isInfrared, let vision = frame.personMask {
            mask = HybridMask.combine(depth: mask, vision: Mask8(buffer: vision), downsample: downsample)
        }
        let hybrid = stopwatch.lap()
        let smoothed = smoother.smooth(mask)
        let smooth = stopwatch.lap()
        maskLock.withLock {
            maskTimings.masks += 1
            maskTimings.threshold += timings.threshold
            maskTimings.holes += timings.holes
            maskTimings.morphology += timings.morphology
            maskTimings.hybrid += hybrid
            maskTimings.smooth += smooth
        }
        return smoothed
    }
}

// MARK: - Private

private extension EffectProcessor {
    /// Маски нет (глубина или Vision ещё не готовы) — весь кадр считается фоном: лучше на миг спрятать
    /// человека, чем показать то, что пользователь хотел скрыть.
    func maskImage(for frame: VideoFrame, configuration: EffectsConfiguration, extent: CGRect) -> CIImage {
        maskInUse = true
        let buffer: CVPixelBuffer? = if configuration.sourceHasDepth {
            currentDepthMask(for: frame, configuration: configuration).flatMap(maskBuffer)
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

    /// Голограмма вместо кадра: шейдер по глубине плюс свечение. Глубины ещё нет — чёрный кадр.
    func renderHologram(_ frame: VideoFrame, configuration: EffectsConfiguration, extent: CGRect,
                        started: TimeInterval) -> CVPixelBuffer? {
        guard let buffer = pool(width: frame.width, height: frame.height).make() else {
            return nil
        }
        let rendered = frame.depth.flatMap { depth in
            hologram?.render(depth: depth, farMillimeters: Float(configuration.settings.depthThreshold * 10),
                             style: configuration.settings.hologramStyle)
        }
        let maskReady = ProcessInfo.processInfo.systemUptime
        var output = CIImage(color: .black).cropped(to: extent)
        if let rendered {
            let lines = CIImage(cvPixelBuffer: rendered)
            let scaled = lines.transformed(by: CGAffineTransform(scaleX: extent.width / lines.extent.width,
                                                                 y: extent.height / lines.extent.height))
            let glow = scaled.clampedToExtent().applyingGaussianBlur(sigma: 4).cropped(to: extent)
            let add = CIFilter.additionCompositing()
            add.inputImage = scaled
            add.backgroundImage = glow
            output = add.outputImage?.cropped(to: extent) ?? scaled
        }
        context.render(output, to: buffer, bounds: extent, colorSpace: nil)
        lastTimes = StageTimes(mask: maskReady - started, composite: ProcessInfo.processInfo.systemUptime - maskReady)
        return buffer
    }

    /// Синхронно — маска этого кадра. Асинхронно — последняя готовая, а этот кадр уходит считаться,
    /// если очередь маски свободна.
    func currentDepthMask(for frame: VideoFrame, configuration: EffectsConfiguration) -> Mask8? {
        guard let maskQueue else {
            return depthPersonMask(for: frame, configuration: configuration)
        }
        let started: Int? = maskLock.withLock {
            guard !maskBusy, frame.depth != nil else {
                return nil
            }
            maskBusy = true
            return maskGeneration
        }
        if let started {
            let job = MaskJob(frame: frame, configuration: configuration)
            maskQueue.async { [self] in
                let mask = depthPersonMask(for: job.frame, configuration: job.configuration)
                maskLock.withLock {
                    if started == maskGeneration, let mask {
                        latestMask = mask
                    }
                    maskBusy = false
                }
            }
        }
        return maskLock.withLock { latestMask }
    }

    /// Без эффектов вызывается на каждом кадре, поэтому работает, только если было что сбрасывать.
    func resetMask() {
        guard maskInUse else {
            return
        }
        maskInUse = false
        maskLock.withLock {
            maskGeneration += 1
            latestMask = nil
        }
        if let maskQueue {
            maskQueue.async { [self] in
                smoother.reset()
            }
        } else {
            smoother.reset()
        }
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

/// Откуда берётся маска: глубина (в цвете с краями Vision, в ИК без них) или Vision вебки.
private struct MaskSource: Equatable {
    let hasDepth: Bool
    let isInfrared: Bool
}

/// Кадр и настройки для очереди маски: буферы только читаются.
private struct MaskJob: @unchecked Sendable {
    let frame: VideoFrame
    let configuration: EffectsConfiguration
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
