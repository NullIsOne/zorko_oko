import CoreGraphics
import CoreMedia
import Foundation
import os
import ZorkoCore

private let previewLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "preview")
private let pipelineLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "pipeline")

/// Кадр источника → распознавание (если нужно) → эффекты → выходной формат → виртуальная камера (FrameSink)
/// и превью в панели. Пока источник не даёт кадров, шлёт свою заглушку с причиной (камера отключена и т. п.).
///
/// Обработка идёт на своей очереди, а не на потоке источника: поток USB Kinect не должен ждать эффектов.
/// Если обработка не успевает, берётся самый свежий кадр, промежуточные пропускаются.
public final class FramePipeline: @unchecked Sendable {
    public struct Placeholder: Equatable, Sendable {
        public var title: String
        public var subtitle: String

        public init(title: String, subtitle: String) {
            self.title = title
            self.subtitle = subtitle
        }
    }

    /// Частота и размер кадров источника (до подгонки под выход).
    public struct Stats: Equatable, Sendable {
        public var fps: Double
        public var inputWidth: Int
        public var inputHeight: Int
        /// Сколько кадров в секунду ушло в камеру (после обработки).
        public var outputFps: Double
        /// Сколько кадров источника в секунду пропущено: обработка не успевала.
        public var droppedFps: Double

        public init(fps: Double, inputWidth: Int, inputHeight: Int, outputFps: Double = 0, droppedFps: Double = 0) {
            self.fps = fps
            self.inputWidth = inputWidth
            self.inputHeight = inputHeight
            self.outputFps = outputFps
            self.droppedFps = droppedFps
        }
    }

    /// Размер превью: маленькая копия кадра, не связанная с буфером, который уходит в камеру.
    public static let previewWidth = 480
    public static let previewHeight = 270

    public let sink: FrameSink

    /// Превью (~10 к/с), частота кадров источника, подключение к камере. Вызываются не на главном потоке.
    public var onPreview: (@Sendable (CGImage) -> Void)?
    public var onStats: (@Sendable (Stats) -> Void)?
    public var onSinkConnection: (@Sendable (Bool) -> Void)?
    /// Читает ли камеру приложение звонка (nil — определить нельзя). Вызывается при изменении.
    public var onOutputInUse: (@Sendable (Bool?) -> Void)?
    /// Средняя яркость цветного кадра 0…1, примерно 2 раза в секунду (для подсказки ночного режима).
    /// В ИК не вызывается: яркость ИК-картинки не говорит о свете в комнате.
    public var onBrightness: (@Sendable (Double) -> Void)?

    /// Превью кто-то видит (панель или окно «Эффекты» открыты). Нет — превью не собираем: это ~1,4 % ядра впустую.
    public var wantsPreview: Bool {
        get { lock.withLock { lockedWantsPreview } }
        set { lock.withLock { lockedWantsPreview = newValue } }
    }

    /// Через сколько обработанных кадров мерить яркость.
    static let brightnessInterval = 15

    private let lock = NSLock()
    private let analyzer: FrameAnalyzer?
    private let effects: EffectProcessor
    private let timerQueue = DispatchQueue(label: "zorko.pipeline.timer")
    private let processingQueue = DispatchQueue(label: "zorko.pipeline.processing", qos: .userInteractive)
    /// Часы для частоты кадров, превью и заглушки; в тестах подставляются, чтобы не зависеть от скорости машины.
    private let clock: @Sendable () -> TimeInterval
    private var timer: DispatchSourceTimer?

    // Под `lock`.
    private var format: OutputFormat
    private var placeholder: Placeholder?
    private var cachedPlaceholder: CachedPlaceholder?
    private var lastFrameAt: TimeInterval = 0
    private var lastPreviewAt: TimeInterval = 0
    private var lockedWantsPreview = true
    private var frameTimes: [TimeInterval] = []
    private var inputWidth = 0
    private var inputHeight = 0
    private var configuration = EffectsConfiguration()
    private var speechDrive = SpeechDrive()
    private var pendingFrame: VideoFrame?
    private var processingScheduled = false
    private var outputTimes: [TimeInterval] = []
    private var dropTimes: [TimeInterval] = []
    private var timings = Timings()

    // Только на `timerQueue`.
    private var lastSinkCheckAt: TimeInterval = 0
    private var sinkConnected = false
    private var outputInUse: Bool?
    private var outputInUseReported = false
    private var lastTimingsLogAt: TimeInterval = 0
    // Только на `processingQueue`.
    private var framesSinceBrightness = 0

    /// `analyzer` — распознавание (Vision) для эффектов, которым нужна маска людей.
    /// `effects` — nil: обработчик по умолчанию создаётся здесь. Значение по умолчанию в Swift подставляется
    /// в месте вызова, и вызов `EffectProcessor()` в нём ломал инкрементальную сборку тестов при смене
    /// сигнатуры `EffectProcessor.init` (устаревший объектный файл ссылался на старый init).
    public convenience init(sink: FrameSink, analyzer: FrameAnalyzer? = nil, effects: EffectProcessor? = nil) {
        self.init(sink: sink, analyzer: analyzer, effects: effects) { ProcessInfo.processInfo.systemUptime }
    }

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    init(sink: FrameSink, analyzer: FrameAnalyzer? = nil, effects: EffectProcessor? = nil,
         clock: @escaping @Sendable () -> TimeInterval) {
        self.sink = sink
        self.analyzer = analyzer
        self.effects = effects ?? EffectProcessor()
        self.format = sink.formats[0]
        self.clock = clock
    }

    /// Громкость звука (после чистки) для приватности в такт речи; с любого потока.
    public func setAudioLevel(_ level: AudioLevel) {
        let now = clock()
        lock.withLock { speechDrive.update(level, now: now) }
    }

    /// Эффекты и возможности источника; применяются со следующего кадра.
    public var effectsConfiguration: EffectsConfiguration {
        get { lock.withLock { configuration } }
        set { lock.withLock { configuration = newValue } }
    }

    /// Формат, который камера не принимает, заменяется её форматом по умолчанию.
    public var outputFormat: OutputFormat {
        get { lock.withLock { format } }
        set { lock.withLock { format = sink.formats.contains(newValue) ? newValue : sink.formats[0] } }
    }

    public func start() {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now(), repeating: 0.2)
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        timer.resume()
        self.timer = timer
    }

    public func shutdown() {
        timer?.cancel()
        timer = nil
        sink.disconnect()
    }

    /// nil — источник работает, заглушка не нужна.
    public func setPlaceholder(_ placeholder: Placeholder?) {
        lock.withLock { self.placeholder = placeholder }
    }

    /// Вызывается на потоке источника, возвращается сразу.
    public func push(_ frame: VideoFrame) {
        let now = clock()
        let schedule = lock.withLock { () -> Bool in
            lastFrameAt = now
            frameTimes.append(now)
            inputWidth = frame.width
            inputHeight = frame.height
            if pendingFrame != nil {
                // Обработка не успела взять прежний кадр: он пропущен.
                timings.dropped += 1
                dropTimes.append(now)
            }
            pendingFrame = frame
            guard !processingScheduled else {
                return false
            }
            processingScheduled = true
            return true
        }
        if schedule {
            processingQueue.async { [self] in
                drain()
            }
        }
    }

    /// Дождаться, пока обработаются уже полученные кадры (для тестов).
    func waitUntilIdle() {
        processingQueue.sync {}
    }

    /// Проход таймера (5 раз в секунду): частота кадров, заглушка, подключение к камере.
    /// Открыт для тестов, чтобы не ждать таймер.
    func tick(now: TimeInterval? = nil) {
        let now = now ?? clock()
        checkSinkConnection(now: now)
        let (stats, placeholderFrame) = lock.withLock { () -> (Stats, CVPixelBuffer?) in
            frameTimes.removeAll { now - $0 > 1 }
            outputTimes.removeAll { now - $0 > 1 }
            dropTimes.removeAll { now - $0 > 1 }
            guard let placeholder, now - lastFrameAt > 0.5 else {
                let stats = Stats(fps: Double(frameTimes.count), inputWidth: inputWidth, inputHeight: inputHeight,
                                  outputFps: Double(outputTimes.count), droppedFps: Double(dropTimes.count))
                return (stats, nil)
            }
            return (Stats(fps: 0, inputWidth: 0, inputHeight: 0), placeholderBufferLocked(placeholder))
        }
        onStats?(stats)
        logTimingsIfDue(now: now, stats: stats)
        if let placeholderFrame {
            sink.send(placeholderFrame, time: SampleBuffers.hostTimeNow)
            emitPreviewIfDue(placeholderFrame, now: now, interval: 0.5)
        }
    }
}

// MARK: - Private

private extension FramePipeline {
    struct CachedPlaceholder {
        let placeholder: Placeholder
        let format: OutputFormat
        let buffer: CVPixelBuffer
    }

    /// Суммарное время шагов обработки для замеров (лог раз в 5 с).
    struct Timings {
        var frames = 0
        var dropped = 0
        var analyze: TimeInterval = 0
        var mask: TimeInterval = 0
        var composite: TimeInterval = 0
        var send: TimeInterval = 0
        var preview: TimeInterval = 0
    }

    /// Обработка свежих кадров, пока они есть. Только на `processingQueue`.
    func drain() {
        while let frame = nextFrame() {
            process(frame)
        }
    }

    func nextFrame() -> VideoFrame? {
        lock.withLock {
            guard let frame = pendingFrame else {
                processingScheduled = false
                return nil
            }
            pendingFrame = nil
            return frame
        }
    }

    func process(_ input: VideoFrame) {
        var (configuration, format) = lock.withLock { (self.configuration, self.format) }
        let frameStarted = clock()
        configuration.speech = lock.withLock { speechDrive.current(now: frameStarted) }
        let requirements = configuration.requirements
        reportBrightnessIfDue(input, configuration: configuration)
        let started = ProcessInfo.processInfo.systemUptime
        // Анализатор вызываем и без требований: так он сбрасывает прежнюю маску.
        let frame = analyzer?.analyze(input, requirements: requirements) ?? input
        let analyzed = ProcessInfo.processInfo.systemUptime
        guard let output = effects.render(frame, configuration: configuration, to: format) else {
            return
        }
        let stageTimes = effects.lastTimes
        let scaled = ProcessInfo.processInfo.systemUptime
        sink.send(output, time: frame.time)
        let sent = ProcessInfo.processInfo.systemUptime
        let sentAt = clock()
        emitPreviewIfDue(output, now: sentAt, interval: 0.1)
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            outputTimes.append(sentAt)
            timings.frames += 1
            timings.analyze += analyzed - started
            timings.mask += stageTimes.mask
            timings.composite += stageTimes.composite
            timings.send += sent - scaled
            timings.preview += now - sent
        }
    }

    func reportBrightnessIfDue(_ frame: VideoFrame, configuration: EffectsConfiguration) {
        framesSinceBrightness += 1
        guard let onBrightness, !configuration.isInfrared, framesSinceBrightness >= Self.brightnessInterval else {
            return
        }
        framesSinceBrightness = 0
        onBrightness(FrameBrightness.average(frame.pixelBuffer))
    }

    /// Раз в 5 с: частота на входе и выходе и время шагов — для замеров по эффектам.
    func logTimingsIfDue(now: TimeInterval, stats: Stats) {
        guard now - lastTimingsLogAt >= 5 else {
            return
        }
        lastTimingsLogAt = now
        let (timings, requirements, background) = lock.withLock {
            defer { self.timings = Timings() }
            return (self.timings, configuration.requirements, configuration.settings.effectiveBackground)
        }
        guard timings.frames > 0 else {
            return
        }
        let parts = effects.takeMaskTimings()
        let ms = { (value: TimeInterval) in
            value / Double(timings.frames) * 1000
        }
        let message = String(
            format: "in %.0f fps, out %.0f fps, dropped %d, vision %.1f ms, mask %.1f ms, render %.1f ms, "
                + "send %.1f ms, preview %.1f ms",
            stats.fps, stats.outputFps, timings.dropped, ms(timings.analyze), ms(timings.mask),
            ms(timings.composite), ms(timings.send), ms(timings.preview)
        )
        pipelineLog.notice("""
        \(message, privacy: .public), background \(background.rawValue, privacy: .public), \
        requirements \(requirements.rawValue)
        """)
        guard parts.masks > 0 else {
            return
        }
        let partMs = { (value: TimeInterval) in
            value / Double(parts.masks) * 1000
        }
        let partsMessage = String(format: "mask parts (%d masks): threshold %.1f ms, holes %.1f ms, "
            + "morphology %.1f ms, hybrid %.1f ms, smooth %.1f ms",
            parts.masks, partMs(parts.threshold), partMs(parts.holes), partMs(parts.morphology),
            partMs(parts.hybrid), partMs(parts.smooth))
        pipelineLog.notice("\(partsMessage, privacy: .public)")
    }

    /// Раз в 2 с: подключиться к камере, если её ещё не было, и сообщить о смене подключения и занятости.
    func checkSinkConnection(now: TimeInterval) {
        guard now - lastSinkCheckAt >= 2 else {
            return
        }
        lastSinkCheckAt = now
        let connected = sink.connectIfNeeded()
        if connected != sinkConnected {
            sinkConnected = connected
            onSinkConnection?(connected)
        }
        let inUse = connected ? sink.isOutputInUse : nil
        if !outputInUseReported || inUse != outputInUse {
            outputInUseReported = true
            outputInUse = inUse
            onOutputInUse?(inUse)
        }
    }

    /// Вызывать под `lock`.
    func placeholderBufferLocked(_ placeholder: Placeholder) -> CVPixelBuffer? {
        if let cached = cachedPlaceholder, cached.placeholder == placeholder, cached.format == format {
            return cached.buffer
        }
        guard let buffer = PlaceholderImage.make(title: placeholder.title, subtitle: placeholder.subtitle,
                                                 format: format)
        else {
            return nil
        }
        cachedPlaceholder = CachedPlaceholder(placeholder: placeholder, format: format, buffer: buffer)
        return buffer
    }

    func emitPreviewIfDue(_ buffer: CVPixelBuffer, now: TimeInterval, interval: TimeInterval) {
        let isDue = lock.withLock { () -> Bool in
            guard lockedWantsPreview, now - lastPreviewAt >= interval else {
                return false
            }
            lastPreviewAt = now
            return true
        }
        guard isDue, let onPreview else {
            return
        }
        guard let image = PreviewImage.make(from: buffer, width: Self.previewWidth, height: Self.previewHeight) else {
            previewLog.error("preview image failed")
            return
        }
        onPreview(image)
    }
}
