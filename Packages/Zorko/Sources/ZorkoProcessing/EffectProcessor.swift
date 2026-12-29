import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal
import ZorkoCore
import ZorkoEffects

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
    var speech = SpeechPulse.silent

    public func apply(to image: CIImage, mask: CIImage?) -> CIImage {
        guard let mask else {
            return image
        }
        return withPerson(image, over: backdrop(image), mask: mask)
    }

    /// Человека заменил аватар с телом: фон — весь кадр, вместе с самим человеком. Приватность применяется до размытия:
    /// иначе из-под силуэта проступило бы настоящее размытое тело.
    func withoutPerson(_ image: CIImage, mask: CIImage) -> CIImage {
        switch settings.privacy {
        case .off, .hologram: backdrop(image)
        case .silhouette, .stylized: backdrop(withPerson(image, over: image, mask: mask))
        }
    }
}

// MARK: - Private

private extension PersonEffect {
    /// Человек по маске поверх `background`, с приватностью и её контуром.
    func withPerson(_ image: CIImage, over background: CIImage, mask: CIImage) -> CIImage {
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = personLayer(image)
        blend.backgroundImage = background
        blend.maskImage = mask
        let composed = blend.outputImage?.cropped(to: image.extent) ?? image
        switch settings.privacy {
        case .silhouette:
            // Контур пульсирует в такт речи: толще и ярче, когда говорят.
            return withContour(composed, mask: mask, radius: Self.contourRadius + Float(speech.pulse) * 4,
                               brightness: 0.7 + 0.3 * speech.pulse)
        case .stylized where speech.flash > 0.05:
            // Контур стилизации вспыхивает на пиках громкости.
            return withContour(composed, mask: mask, radius: Self.contourRadius, brightness: speech.flash)
        default:
            return composed
        }
    }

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

    /// Светлый контур по краю маски: расширение маски минус сужение. `brightness` 0…1 — сила контура.
    func withContour(_ image: CIImage, mask: CIImage, radius: Float, brightness: Double) -> CIImage {
        let extent = image.extent
        let outer = CIFilter.morphologyMaximum()
        outer.inputImage = mask.clampedToExtent()
        outer.radius = radius
        let inner = CIFilter.morphologyMinimum()
        inner.inputImage = mask.clampedToExtent()
        inner.radius = radius
        let difference = CIFilter.differenceBlendMode()
        difference.inputImage = outer.outputImage
        difference.backgroundImage = inner.outputImage
        guard var edge = difference.outputImage?.cropped(to: extent) else {
            return image
        }
        if brightness < 0.999 {
            let fade = CIFilter.colorMatrix()
            fade.inputImage = edge
            let value = CGFloat(min(max(brightness, 0), 1))
            fade.rVector = CIVector(x: value, y: 0, z: 0, w: 0)
            edge = fade.outputImage?.cropped(to: extent) ?? edge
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
        /// Рендер Core Image на GPU (эффект и растяжение до выхода) до готового буфера.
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

    /// Сколько занял один свой эффект, с.
    public struct CustomEffectTime: Equatable, Sendable {
        public let name: String
        public let duration: TimeInterval
    }

    /// Растушёвка края маски, пиксели кадра 640×480.
    static let featherSigma: Double = 1.5
    /// Маску глубины считаем вдвое меньше кадра (640×480 → 320×240): вчетверо быстрее, а края всё равно
    /// растушёвываются при растяжении.
    static let maskDownsample = 2
    /// Маска глубины считается не чаще 15 раз в секунду: между ними кадр берёт последнюю готовую, а резких
    /// скачков края нет благодаря сглаживанию во времени (`MaskSmoother`). Половина работы маски на 30 к/с.
    public static let defaultMaskInterval: TimeInterval = 1.0 / 15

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
    private let maskInterval: TimeInterval
    private let maskLock = NSLock()
    // Под `maskLock`.
    private var latestMask: Mask8?
    private var maskBusy = false
    private var maskGeneration = 0
    private var lastMaskStartedAt: TimeInterval = -.infinity
    private var maskTimings = MaskTimings()
    /// Свой эффект перестал работать (сломался или слишком медленный) — один раз на отказ, на потоке обработки.
    public var onEffectFailure: (@Sendable (UUID, EffectError) -> Void)?
    // Только на потоке обработки.
    /// Об отказах этих эффектов уже сказано.
    private var failedEffects: Set<UUID> = []
    /// Есть ли что сбрасывать: маска или сглаживание после прошлого кадра с эффектом.
    private var maskInUse = false
    /// Запомнить вход цепочки своих эффектов ближайшего кадра — для `measureCustomEffects`.
    var keepsChainInput = false
    private var chainInput: EffectFrame?
    /// Источник маски прошлого кадра: при смене (Kinect ↔ вебка, цвет ↔ ИК) старая маска не годится.
    private var lastMaskSource: MaskSource?

    /// `asyncMask` — считать маску глубины на отдельной очереди и не держать ею кадр (так в приложении;
    /// в тестах маска считается сразу, чтобы результат был предсказуем).
    /// `maskInterval` — не чаще одной асинхронной маски за это время.
    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), asyncMask: Bool = false,
                maskInterval: TimeInterval = EffectProcessor.defaultMaskInterval) {
        self.maskInterval = maskInterval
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

    /// Кадр с эффектами, растянутый до выходного формата, — одним рендером на GPU: кадрирование по центру
    /// и масштаб Lanczos идут в том же графе Core Image, что и эффект. Без эффектов — только кадрирование
    /// и масштаб. Растяжение vImage на процессоре стоило ~9% CPU даже без эффектов (замер 17.12).
    public func render(_ frame: VideoFrame, configuration: EffectsConfiguration, to format: OutputFormat) -> CVPixelBuffer? {
        let started = ProcessInfo.processInfo.systemUptime
        let image = effectImage(frame, configuration: configuration, format: format)
        let maskReady = ProcessInfo.processInfo.systemUptime
        let output = Self.fitted(image, width: format.width, height: format.height)
        guard let buffer = pool(width: format.width, height: format.height).make() else {
            return nil
        }
        context.render(output, to: buffer, bounds: CGRect(x: 0, y: 0, width: format.width, height: format.height),
                       colorSpace: nil)
        lastTimes = StageTimes(mask: maskReady - started, composite: ProcessInfo.processInfo.systemUptime - maskReady)
        return buffer
    }

    /// Только эффект, в разрешении источника; nil — эффекты выключены. Для тестов на синтетических кадрах.
    public func process(_ frame: VideoFrame, configuration: EffectsConfiguration) -> CVPixelBuffer? {
        let image = effectImage(frame, configuration: configuration)
        guard configuration.isActive, let buffer = pool(width: frame.width, height: frame.height).make() else {
            return nil
        }
        context.render(image, to: buffer, bounds: image.extent, colorSpace: nil)
        return buffer
    }

    /// Кадрирование по центру до пропорций выхода и масштаб до его размера (как `FrameRenderer`, но на GPU).
    static func fitted(_ image: CIImage, width: Int, height: Int) -> CIImage {
        let flipped = visibleRect(image.extent, width: width, height: height)
        guard flipped.width > 0, flipped.height > 0 else {
            return image
        }
        let cropped = image.cropped(to: flipped).transformed(by: CGAffineTransform(translationX: -flipped.minX,
                                                                                    y: -flipped.minY))
        let scale = CGFloat(width) / flipped.width
        guard scale != 1 || CGFloat(height) != flipped.height else {
            return cropped
        }
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = cropped
        lanczos.scale = Float(scale)
        lanczos.aspectRatio = Float((CGFloat(height) / flipped.height) / scale)
        return (lanczos.outputImage ?? cropped).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// Часть кадра, которая попадёт в выход: кадрирование по центру, y снизу.
    static func visibleRect(_ extent: CGRect, width: Int, height: Int) -> CGRect {
        let crop = FrameGeometry.aspectFillCrop(sourceWidth: Int(extent.width), sourceHeight: Int(extent.height),
                                                targetWidth: width, targetHeight: height)
        // Core Image считает y снизу: тот же прямоугольник, отражённый по вертикали.
        return CGRect(x: crop.minX, y: extent.height - crop.maxY, width: crop.width, height: crop.height)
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

    /// Время каждого своего эффекта на последнем кадре (при `keepsChainInput`). Core Image рендерит всю цепочку одним
    /// проходом, поэтому для замера каждый эффект рендерится отдельно — только для отладки и не на каждый кадр.
    func measureCustomEffects(_ configuration: EffectsConfiguration) -> [CustomEffectTime] {
        guard var input = chainInput else {
            return []
        }
        chainInput = nil
        input = configuration.customEffects.prepared(input, available: configuration.availableCapabilities)
        // Вход и маска готовятся заранее, чтобы их цена не досталась первому эффекту.
        input.mask = input.mask.map { rendered($0) }
        input.image = rendered(input.image)
        return configuration.customEffects.active(available: configuration.availableCapabilities).map { effect in
            let started = ProcessInfo.processInfo.systemUptime
            input.image = rendered(effect.apply(to: input))
            return CustomEffectTime(name: effect.effect.name, duration: ProcessInfo.processInfo.systemUptime - started)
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

    /// Граф Core Image кадра с эффектами (без рендера); эффекты выключены — сам кадр. `format` — выход, по которому
    /// кадр потом обрежется; nil — кадр остаётся целым.
    func effectImage(_ frame: VideoFrame, configuration: EffectsConfiguration, format: OutputFormat? = nil) -> CIImage {
        let maskSource = MaskSource(hasDepth: configuration.sourceHasDepth, isInfrared: configuration.isInfrared)
        if maskSource != lastMaskSource {
            lastMaskSource = maskSource
            resetMask()
        }
        let image = CIImage(cvPixelBuffer: frame.pixelBuffer)
        guard configuration.isActive else {
            resetMask()
            nightLevels.reset()
            return image
        }
        let mask = configuration.needsPersonMask
            ? maskImage(for: frame, configuration: configuration, extent: image.extent)
            : nil
        let base = baseImage(frame, image: image, mask: mask, configuration: configuration)
        guard configuration.hasCustomEffects else {
            return base
        }
        // Свои эффекты — поверх фона, приватности и «глаз и рта».
        let visible = format.map { Self.visibleRect(base.extent, width: $0.width, height: $0.height) }
        let input = EffectFrame(image: base, mask: mask, depth: frame.depth, face: frame.face, avatarRig: frame.avatarRig,
                                visible: visible)
        if keepsChainInput {
            chainInput = input
        }
        let result = configuration.customEffects.apply(to: input, available: configuration.availableCapabilities)
        reportFailures(configuration)
        return result
    }

    /// Сообщить о своих эффектах, которые отказали на этом кадре.
    func reportFailures(_ configuration: EffectsConfiguration) {
        var failed: Set<UUID> = []
        for effect in configuration.customEffects.active(available: configuration.availableCapabilities) {
            guard let failure = effect.failure else {
                continue
            }
            failed.insert(effect.id)
            if !failedEffects.contains(effect.id) {
                onEffectFailure?(effect.id, failure)
            }
        }
        failedEffects = failed
    }

    /// Картинка, отрендеренная в свой буфер.
    func rendered(_ image: CIImage) -> CIImage {
        guard let buffer = pool(width: Int(image.extent.width), height: Int(image.extent.height)).make() else {
            return image
        }
        context.render(image, to: buffer, bounds: image.extent, colorSpace: nil)
        return CIImage(cvPixelBuffer: buffer)
    }

    /// Встроенные эффекты: голограмма или ночь, фон и приватность, поверх — «глаза и рот».
    func baseImage(_ frame: VideoFrame, image: CIImage, mask: CIImage?, configuration: EffectsConfiguration) -> CIImage {
        if configuration.isHologramActive {
            let hologram = hologramImage(frame, configuration: configuration, extent: image.extent)
            return withFaceFeatures(hologram, original: image, frame: frame, configuration: configuration)
        }
        var output = image
        if configuration.isNightActive {
            let levels = nightLevels.update(from: frame.pixelBuffer)
            output = NightEffect(levels: levels, tint: configuration.settings.nightTint).apply(to: output, mask: nil)
        } else {
            nightLevels.reset()
        }
        var effect = PersonEffect(settings: configuration.settings, images: images)
        effect.speech = configuration.activeSpeech
        // Маска могла понадобиться только своим эффектам.
        let effectMask = configuration.settings.needsPersonMask ? mask : nil
        // Аватар с телом рисуется позже, поверх: под ним и вокруг него — только фон, поэтому его силуэт здесь не нужен.
        let replacement = configuration.settings.effectiveBackground == .off ? 0 : configuration.personReplacement(frame.avatarRig)
        let withoutPerson = replacement > 0 ? effectMask.map { effect.withoutPerson(output, mask: $0) } : nil
        if let withoutPerson, replacement >= 1 {
            return withoutPerson
        }
        let applied = withFaceFeatures(effect.apply(to: output, mask: effectMask), original: output, frame: frame,
                                       configuration: configuration)
        guard let withoutPerson else {
            return applied
        }
        // Аватар появляется или гаснет — человек возвращается в фон и из фона так же плавно.
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = applied
        dissolve.targetImage = withoutPerson
        dissolve.time = Float(replacement)
        return dissolve.outputImage?.cropped(to: image.extent) ?? withoutPerson
    }

    /// Мягкая приватность: глаза и рот из настоящего кадра поверх эффекта, со светлым тонким контуром.
    /// Рот открывается по громкости речи. Ориентиров нет (лицо не найдено) — эффект как есть.
    func withFaceFeatures(_ effected: CIImage, original: CIImage, frame: VideoFrame,
                          configuration: EffectsConfiguration) -> CIImage {
        guard configuration.showsFaceFeatures, let face = frame.face,
              let mask = FaceFeatureMask.image(face, size: effected.extent.size, mouthOpen: configuration.speech.pulse)
        else {
            return effected
        }
        let extent = effected.extent
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = original
        blend.backgroundImage = effected
        blend.maskImage = mask
        let composed = blend.outputImage?.cropped(to: extent) ?? effected
        // Контур: край маски чуть светлее, чтобы глаза и рот читались на любом фоне.
        let edge = mask.applyingFilter("CIMorphologyGradient", parameters: [kCIInputRadiusKey: 1.5]).cropped(to: extent)
        let outline = CIFilter.blendWithRedMask()
        outline.inputImage = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.6)).cropped(to: extent)
        outline.backgroundImage = composed
        outline.maskImage = edge
        return outline.outputImage?.cropped(to: extent) ?? composed
    }

    /// Голограмма вместо кадра: шейдер по глубине плюс свечение. Глубины ещё нет — чёрный кадр.
    func hologramImage(_ frame: VideoFrame, configuration: EffectsConfiguration, extent: CGRect) -> CIImage {
        // Волны в такт речи идут от рта, если ориентиры лица есть («глаза и рот»), иначе от центра головы.
        let mouth = frame.face?.mouthCenter
        let rendered = frame.depth.flatMap { depth in
            hologram?.render(depth: depth, farMillimeters: Float(configuration.settings.depthThreshold * 10),
                             style: configuration.settings.hologramStyle, speech: configuration.activeSpeech,
                             mouth: mouth)
        }
        var output = CIImage(color: .black).cropped(to: extent)
        if let rendered {
            let lines = CIImage(cvPixelBuffer: rendered)
            let scaled = lines.transformed(by: CGAffineTransform(scaleX: extent.width / lines.extent.width,
                                                                 y: extent.height / lines.extent.height))
            // Голограмма светится в такт речи: ярче строки и точки, сильнее свечение.
            let pulse = configuration.activeSpeech.pulse
            let glow = scaled.clampedToExtent().applyingGaussianBlur(sigma: 4 + 4 * pulse).cropped(to: extent)
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: pulse * 1.2])
            let add = CIFilter.additionCompositing()
            add.inputImage = scaled
            add.backgroundImage = glow
            output = add.outputImage?.cropped(to: extent) ?? scaled
        }
        return output
    }

    /// Синхронно — маска этого кадра. Асинхронно — последняя готовая, а этот кадр уходит считаться,
    /// если очередь маски свободна.
    func currentDepthMask(for frame: VideoFrame, configuration: EffectsConfiguration) -> Mask8? {
        guard let maskQueue else {
            return depthPersonMask(for: frame, configuration: configuration)
        }
        let now = ProcessInfo.processInfo.systemUptime
        // Готовую маску берём до запуска расчёта, иначе быстрый расчёт успевает попасть в этот же кадр.
        let (ready, started): (Mask8?, Int?) = maskLock.withLock {
            // Первая маска после сброса — сразу, дальше не чаще `maskInterval`.
            guard !maskBusy, frame.depth != nil, latestMask == nil || now - lastMaskStartedAt >= maskInterval else {
                return (latestMask, nil)
            }
            maskBusy = true
            lastMaskStartedAt = now
            return (latestMask, maskGeneration)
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
        return ready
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
