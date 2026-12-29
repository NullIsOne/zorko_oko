import CoreGraphics
import CoreMedia
import Foundation
import os
import ZorkoCore
import ZorkoEffects

private let previewLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "preview")
private let pipelineLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "pipeline")

/// Кадр источника → распознавание (если нужно) → эффекты → выходной формат → виртуальная камера (FrameSink)
/// и превью в панели. Пока источник не даёт кадров, шлёт заглушку: в звонок — выбранную пользователем
/// (`PlaceholderMedia`: стандартная карточка, картинка или видео по кругу), без технических подробностей;
/// причина (камера отключена и т. п.) — только в панели.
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

    /// Замер своих эффектов для отладки.
    public struct EffectTimes: Equatable, Sendable {
        public var effects: [EffectProcessor.CustomEffectTime] = []
        /// Обработка кадра целиком: распознавание, эффекты, рисунок, реакции и субтитры, с.
        public var frame: TimeInterval = 0

        /// Кадр при 30 к/с.
        public static let budget: TimeInterval = 1.0 / 30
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

    /// Замер своих эффектов, примерно 2 раза в секунду, пока включён `measuresEffects`.
    public var onEffectTimes: (@Sendable (EffectTimes) -> Void)?

    /// Мимика аватара с частотой превью, пока включён `measuresEffects`; nil — лица нет или аватара в цепочке нет.
    public var onAvatarRig: (@Sendable (AvatarRig?) -> Void)?

    /// Свой эффект отказал на ходу: его пора выключить и показать причину. Вызывается не на главном потоке.
    public var onEffectFailure: (@Sendable (UUID, EffectError) -> Void)? {
        get { effects.onEffectFailure }
        set { effects.onEffectFailure = newValue }
    }

    /// Мерить каждый свой эффект отдельно (отладка): раз в полсекунды лишний рендер, поэтому по умолчанию выключено.
    public var measuresEffects: Bool {
        get { lock.withLock { lockedMeasuresEffects } }
        set { lock.withLock { lockedMeasuresEffects = newValue } }
    }

    /// Превью кто-то видит (панель или окно «Эффекты» открыты). Нет — превью не собираем: это ~1,4 % ядра впустую.
    public var wantsPreview: Bool {
        get { lock.withLock { lockedWantsPreview } }
        set { lock.withLock { lockedWantsPreview = newValue } }
    }

    /// Превью отражено по горизонтали (как зеркало); кадр в камеру не меняется.
    public var mirrorsPreview: Bool {
        get { lock.withLock { lockedMirrorsPreview } }
        set { lock.withLock { lockedMirrorsPreview = newValue } }
    }

    /// Через сколько обработанных кадров мерить яркость.
    static let brightnessInterval = 15
    /// Через сколько кадров мерить свои эффекты.
    static let measureInterval = 15
    /// Сколько снимок ждёт мимику, с.
    static let rigTimeout: TimeInterval = 0.5

    private let lock = NSLock()
    private let analyzer: FrameAnalyzer?
    private let effects: EffectProcessor
    /// Реакции жестов поверх кадра после эффектов (nil — без реакций).
    private let reactions: ReactionRenderer?
    /// Рисунок в воздухе поверх кадра после эффектов, под реакциями (nil — без рисования).
    private let canvas: AirCanvas?
    /// Субтитры поверх реакций (nil — без субтитров).
    private let subtitles: SubtitleRenderer?
    private let timerQueue = DispatchQueue(label: "zorko.pipeline.timer")
    private let processingQueue = DispatchQueue(label: "zorko.pipeline.processing", qos: .userInteractive)
    /// Часы для частоты кадров, превью и заглушки; в тестах подставляются, чтобы не зависеть от скорости машины.
    private let clock: @Sendable () -> TimeInterval
    private var timer: DispatchSourceTimer?
    /// Кадры видео-заглушки с частотой выхода (только пока она видна). Только на `timerQueue`.
    private var placeholderTimer: DispatchSourceTimer?

    // Под `lock`.
    private var format: OutputFormat
    private var placeholder: Placeholder?
    private var pendingMedia: PlaceholderMedia?
    private var lastFrameAt: TimeInterval = 0
    private var lastPreviewAt: TimeInterval = 0
    private var lockedWantsPreview = true
    private var lockedMirrorsPreview = false
    private var lockedMeasuresEffects = false
    /// Таймеры запущены (`start()`); в тестах — нет, кадры по вызову.
    private var timersStarted = false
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
    /// Кадры видео-заглушки для замеров (лог раз в 5 с): сколько ушло и сколько заняла подготовка кадра.
    private var placeholderTimings = PlaceholderTimings()
    private var sinkConnected = false
    private var outputInUse: Bool?
    private var outputInUseReported = false
    private var lastTimingsLogAt: TimeInterval = 0
    private var media = PlaceholderMedia()
    private var showingPlaceholder = false
    // Только на `processingQueue`.
    private var framesSinceBrightness = 0
    private var framesSinceMeasure = 0
    private var awayMedia: PlaceholderMedia?
    // Под `lock`: «Скоро вернусь» — заглушка, к которой идём, и начало перехода.
    private var awayTarget: PlaceholderMedia?
    private var awayChangedAt: TimeInterval = -.infinity
    /// Под `lock`: кто ждёт кадр-снимок.
    private var captures: [CaptureRequest] = []
    // Под `lock`: затемнение при смене источника жестом.
    private var dimmed = false
    private var dimChangedAt: TimeInterval = -.infinity

    /// `analyzer` — распознавание (Vision) для эффектов, которым нужна маска людей.
    /// `effects` — nil: обработчик по умолчанию создаётся здесь. Значение по умолчанию в Swift подставляется
    /// в месте вызова, и вызов `EffectProcessor()` в нём ломал инкрементальную сборку тестов при смене
    /// сигнатуры `EffectProcessor.init` (устаревший объектный файл ссылался на старый init).
    /// `reactions` — анимации жестов поверх кадра после эффектов, `canvas` — рисунок в воздухе под ними,
    /// `subtitles` — субтитры поверх всего этого.
    public convenience init(sink: FrameSink, analyzer: FrameAnalyzer? = nil, effects: EffectProcessor? = nil,
                            reactions: ReactionRenderer? = nil, canvas: AirCanvas? = nil,
                            subtitles: SubtitleRenderer? = nil) {
        self.init(sink: sink, analyzer: analyzer, effects: effects, reactions: reactions, canvas: canvas,
                  subtitles: subtitles) {
            ProcessInfo.processInfo.systemUptime
        }
    }

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    init(sink: FrameSink, analyzer: FrameAnalyzer? = nil, effects: EffectProcessor? = nil, reactions: ReactionRenderer? = nil,
         canvas: AirCanvas? = nil, subtitles: SubtitleRenderer? = nil, clock: @escaping @Sendable () -> TimeInterval) {
        self.sink = sink
        self.analyzer = analyzer
        self.effects = effects ?? EffectProcessor()
        self.reactions = reactions
        self.canvas = canvas
        self.subtitles = subtitles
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
        lock.withLock { timersStarted = true }
    }

    public func shutdown() {
        timer?.cancel()
        timer = nil
        timerQueue.sync {
            placeholderTimer?.cancel()
            placeholderTimer = nil
        }
        sink.disconnect()
    }

    /// Причина, по которой нет кадров (для журнала); nil — источник работает, заглушка не нужна.
    /// В звонок уходит не этот текст, а `PlaceholderMedia`.
    public func setPlaceholder(_ placeholder: Placeholder?) {
        lock.withLock { self.placeholder = placeholder }
    }

    /// Что показывать собеседникам вместо живого кадра; применяется со следующего прохода таймера.
    public func setPlaceholderMedia(_ media: PlaceholderMedia) {
        lock.withLock { pendingMedia = media }
    }

    /// Длительность плавного перехода между живым кадром и «Скоро вернусь», с.
    public static let awayTransition: TimeInterval = 0.3

    /// «Скоро вернусь»: вместо живого кадра — эта заглушка (с переходом `awayTransition`); nil — живой кадр.
    /// Когда кадров нет вовсе, идёт заглушка «камеры нет» (она важнее).
    public func setAway(_ media: PlaceholderMedia?) {
        let now = clock()
        lock.withLock {
            guard media !== awayTarget else {
                return
            }
            // Переход начинается с текущей точки: смена посреди перехода не даёт скачка.
            let progress = awayProgressLocked(now: now)
            awayChangedAt = now - (media == nil ? 1 - progress : progress) * Self.awayTransition
            awayTarget = media
        }
    }

    /// Затемнить живой кадр (за `awayTransition`) или вернуть его из темноты — смена источника жестом идёт
    /// через затемнение, как у заглушек.
    public func setDimmed(_ dimmed: Bool) {
        let now = clock()
        lock.withLock {
            guard dimmed != self.dimmed else {
                return
            }
            let progress = dimProgressLocked(now: now)
            dimChangedAt = now - (dimmed ? progress : 1 - progress) * Self.awayTransition
            self.dimmed = dimmed
        }
    }

    /// Снимок ближайшего живого кадра с маской, глубиной и мимикой, даже если эффектам они сейчас не нужны (превью нового
    /// эффекта, «Кадр-образец»). Маска или глубина не появились за `timeout` — снимок без них; кадров нет — nil.
    /// `completion` вызывается ровно один раз, не на главном потоке.
    public func captureFrame(timeout: TimeInterval = 2, completion: @escaping @Sendable (CapturedFrame?) -> Void) {
        let now = clock()
        let request = CaptureRequest(deadline: now + timeout, rigDeadline: now + min(Self.rigTimeout, timeout),
                                     completion: completion)
        lock.withLock { captures.append(request) }
    }

    /// Заглушка сейчас уходит в камеру.
    public var isShowingPlaceholder: Bool {
        timerQueue.sync { showingPlaceholder }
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
        let (stats, active, newMedia) = lock.withLock { () -> (Stats, Bool, PlaceholderMedia?) in
            frameTimes.removeAll { now - $0 > 1 }
            outputTimes.removeAll { now - $0 > 1 }
            dropTimes.removeAll { now - $0 > 1 }
            let newMedia = pendingMedia
            pendingMedia = nil
            guard placeholder != nil, now - lastFrameAt > 0.5 else {
                let stats = Stats(fps: Double(frameTimes.count), inputWidth: inputWidth, inputHeight: inputHeight,
                                  outputFps: Double(outputTimes.count), droppedFps: Double(dropTimes.count))
                return (stats, false, newMedia)
            }
            return (Stats(fps: 0, inputWidth: 0, inputHeight: 0), true, newMedia)
        }
        onStats?(stats)
        logTimingsIfDue(now: now, stats: stats)
        if let newMedia {
            media.stop()
            media = newMedia
            restartPlaceholderTimer()
        }
        updatePlaceholder(active: active, now: now)
        cancelCaptures(now: now)
    }

    /// Кадр видео-заглушки (таймер 30 к/с, пока она видна). Открыт для тестов, чтобы не ждать таймер.
    func placeholderTick(now: TimeInterval? = nil) {
        guard showingPlaceholder else {
            return
        }
        sendPlaceholderFrame(now: now ?? clock())
    }
}

// MARK: - Private

private extension FramePipeline {
    /// Лицо видно хотя бы наполовину (ориентиры гаснут плавно) — для букв изо рта.
    static let mouthMinimumOpacity = 0.5

    /// Центр рта в долях кадра выхода (y снизу, как у Core Graphics); лица нет или оно гаснет — nil.
    static func mouth(_ face: FaceFeatures?, sourceSize: CGSize, format: OutputFormat) -> CGPoint? {
        guard let face, face.opacity >= mouthMinimumOpacity, let center = face.mouthCenter else {
            return nil
        }
        return FrameGeometry.outputPoint(center, sourceSize: sourceSize, targetWidth: format.width,
                                         targetHeight: format.height)
    }

    /// Суммарное время шагов обработки для замеров (лог раз в 5 с).
    struct Timings {
        var frames = 0
        var dropped = 0
        var analyze: TimeInterval = 0
        var mask: TimeInterval = 0
        var composite: TimeInterval = 0
        var reactions: TimeInterval = 0
        var send: TimeInterval = 0
        var preview: TimeInterval = 0
    }

    struct CaptureRequest {
        let deadline: TimeInterval
        /// Мимику ждём недолго: лица в кадре может и не быть.
        let rigDeadline: TimeInterval
        let completion: @Sendable (CapturedFrame?) -> Void
    }

    struct PlaceholderTimings {
        var since: TimeInterval = 0
        var frames = 0
        var total: TimeInterval = 0
        var worst: TimeInterval = 0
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
        var (configuration, format, capturing) = lock.withLock { (self.configuration, self.format, !captures.isEmpty) }
        let frameStarted = clock()
        configuration.speech = lock.withLock { speechDrive.current(now: frameStarted) }
        // «Буквы изо рта» просят ориентиры лица; эффектам лицо отдаётся, только если его просили они.
        let wantsMouth = subtitles?.wantsMouth == true
        var requirements = configuration.requirements.union(wantsMouth ? .faceLandmarks : [])
        if capturing {
            requirements.formUnion(configuration.maskRequirements.union(.avatarRig))
        }
        reportBrightnessIfDue(input, configuration: configuration)
        let started = ProcessInfo.processInfo.systemUptime
        // Анализатор вызываем и без требований: так он сбрасывает прежнюю маску.
        let analyzedFrame = analyzer?.analyze(input, requirements: requirements) ?? input
        var frame = analyzedFrame
        if !configuration.requirements.contains(.faceLandmarks) {
            frame.face = nil
        }
        if capturing {
            finishCaptures(frame, configuration: configuration, now: frameStarted)
        }
        let sourceSize = CGSize(width: input.width, height: input.height)
        subtitles?.mouth = wantsMouth ? Self.mouth(analyzedFrame.face, sourceSize: sourceSize, format: format) : nil
        let analyzed = ProcessInfo.processInfo.systemUptime
        let measuring = isMeasureDue()
        effects.keepsChainInput = measuring
        guard let rendered = effects.render(frame, configuration: configuration, to: format) else {
            return
        }
        // Рисунок, реакции и субтитры — поверх эффектов и приватности, но под «Скоро вернусь»: поверх заглушек
        // их не видно. Рисунок под реакциями: анимация жеста не прячется за линией; субтитры сверху всего.
        let reactionsStarted = ProcessInfo.processInfo.systemUptime
        let drawn = canvas?.render(rendered, sourceSize: sourceSize) ?? rendered
        let preview = previewSlot(now: clock(), interval: 0.1)
        // Зеркальное превью с реакциями и субтитрами: кадр без них отражается, они рисуются поверх — цифры,
        // эмодзи и надписи читаются. Снимается до реакций: они рисуются в тот же буфер.
        let mirroredPreview = preview == true ? mirroredPreviewWithOverlays(drawn, sourceSize: sourceSize) : nil
        let reacted = reactions?.render(drawn, sourceSize: sourceSize) ?? drawn
        let decorated = subtitles?.render(reacted) ?? reacted
        let reactionsTime = ProcessInfo.processInfo.systemUptime - reactionsStarted
        let dim = lock.withLock { dimProgressLocked(now: clock()) }
        if dim > 0 {
            FrameBlend.darken(decorated, amount: dim)
        }
        let output = applyAway(to: decorated, format: format, now: clock())
        let stageTimes = effects.lastTimes
        let scaled = ProcessInfo.processInfo.systemUptime
        sink.send(output, time: frame.time)
        let sent = ProcessInfo.processInfo.systemUptime
        let sentAt = clock()
        if let mirroredPreview {
            onPreview?(mirroredPreview)
        } else if let preview {
            emitPreview(output, mirrored: preview)
        }
        if preview != nil, let onAvatarRig, measuresEffects {
            onAvatarRig(analyzedFrame.avatarRig)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if measuring {
            // После отправки: замер задерживает только следующий кадр.
            onEffectTimes?(EffectTimes(effects: effects.measureCustomEffects(configuration), frame: scaled - started))
        }
        lock.withLock {
            outputTimes.append(sentAt)
            timings.frames += 1
            timings.analyze += analyzed - started
            timings.mask += stageTimes.mask
            timings.composite += stageTimes.composite
            timings.reactions += reactionsTime
            timings.send += sent - scaled
            timings.preview += now - sent
        }
    }

    /// Только на `processingQueue`: пора ли мерить свои эффекты.
    func isMeasureDue() -> Bool {
        framesSinceMeasure += 1
        guard framesSinceMeasure >= Self.measureInterval, onEffectTimes != nil, measuresEffects else {
            return false
        }
        framesSinceMeasure = 0
        return true
    }

    /// Только на `processingQueue`: отдать снимок, когда маска и глубина готовы или ждать больше нельзя.
    func finishCaptures(_ frame: VideoFrame, configuration: EffectsConfiguration, now: TimeInterval) {
        let needed = configuration.maskRequirements
        let ready = (!needed.contains(.depth) || frame.depth != nil)
            && (!needed.contains(.personMask) || frame.personMask != nil)
        let hasRig = frame.avatarRig != nil
        func isFinished(_ request: CaptureRequest) -> Bool {
            now >= request.deadline || ready && (hasRig || now >= request.rigDeadline)
        }
        let finished = lock.withLock { () -> [CaptureRequest] in
            defer { captures.removeAll(where: isFinished) }
            return captures.filter(isFinished)
        }
        guard !finished.isEmpty else {
            return
        }
        let captured = CapturedFrame(copying: frame, configuration: configuration)
        finished.forEach { $0.completion(captured) }
    }

    /// Живых кадров нет дольше полусекунды — ждать снимок нечего.
    func cancelCaptures(now: TimeInterval) {
        let cancelled = lock.withLock { () -> [CaptureRequest] in
            guard now - lastFrameAt > 0.5 else {
                return []
            }
            defer { captures = [] }
            return captures
        }
        cancelled.forEach { $0.completion(nil) }
    }

    /// Под `lock`: затемнение сейчас (0 — живой кадр, 1 — чёрный).
    func dimProgressLocked(now: TimeInterval) -> Double {
        let elapsed = min(max((now - dimChangedAt) / Self.awayTransition, 0), 1)
        return dimmed ? elapsed : 1 - elapsed
    }

    /// Под `lock`: доля «Скоро вернусь» в кадре сейчас (0 — живой кадр, 1 — заглушка).
    func awayProgressLocked(now: TimeInterval) -> Double {
        let elapsed = min(max((now - awayChangedAt) / Self.awayTransition, 0), 1)
        return awayTarget == nil ? 1 - elapsed : elapsed
    }

    /// Только на `processingQueue`: живой кадр → «Скоро вернусь» с переходом. Пока заглушка не видна, её видео
    /// не декодируется.
    func applyAway(to live: CVPixelBuffer, format: OutputFormat, now: TimeInterval) -> CVPixelBuffer {
        let (target, progress) = lock.withLock { (awayTarget, awayProgressLocked(now: now)) }
        if let target, target !== awayMedia {
            awayMedia?.stop()
            awayMedia = target
        }
        guard progress > 0, let media = awayMedia else {
            if let awayMedia, target == nil {
                awayMedia.stop()
                self.awayMedia = nil
            }
            return live
        }
        guard let away = media.frame(format: format, now: now) else {
            return live
        }
        guard progress < 1 else {
            return away
        }
        return FrameBlend.mix(live, away, amount: progress) ?? live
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
                + "reactions %.1f ms, send %.1f ms, preview %.1f ms",
            stats.fps, stats.outputFps, timings.dropped, ms(timings.analyze), ms(timings.mask),
            ms(timings.composite), ms(timings.reactions), ms(timings.send), ms(timings.preview)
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
    /// Только на `timerQueue` (или в тесте вместо таймера): заглушка появилась, идёт или пропала. Картинка
    /// и карточка шлются с проходом таймера (5 раз в секунду), видео — своим таймером с частотой выхода.
    func updatePlaceholder(active: Bool, now: TimeInterval) {
        guard active else {
            if showingPlaceholder {
                showingPlaceholder = false
                placeholderTimer?.cancel()
                placeholderTimer = nil
                media.stop()
                pipelineLog.notice("placeholder hidden")
            }
            return
        }
        if !showingPlaceholder {
            showingPlaceholder = true
            pipelineLog.notice("placeholder shown")
            restartPlaceholderTimer()
        }
        if !media.isAnimated {
            sendPlaceholderFrame(now: now)
        }
    }

    /// Таймер кадров видео-заглушки: только пока она видна и только после `start()` (в тестах кадры — по вызову).
    func restartPlaceholderTimer() {
        placeholderTimer?.cancel()
        placeholderTimer = nil
        guard showingPlaceholder, media.isAnimated, lock.withLock({ timersStarted }) else {
            return
        }
        let placeholderTimer = DispatchSource.makeTimerSource(queue: timerQueue)
        placeholderTimer.schedule(deadline: .now(), repeating: 1 / PlaceholderMedia.frameRate)
        placeholderTimer.setEventHandler { [weak self] in
            self?.placeholderTick()
        }
        placeholderTimer.resume()
        self.placeholderTimer = placeholderTimer
    }

    func sendPlaceholderFrame(now: TimeInterval) {
        let format = lock.withLock { self.format }
        let started = ProcessInfo.processInfo.systemUptime
        guard let frame = media.frame(format: format, now: now) else {
            return
        }
        sink.send(frame, time: SampleBuffers.hostTimeNow)
        if media.isAnimated {
            logPlaceholderTimings(frameTime: ProcessInfo.processInfo.systemUptime - started)
        }
        emitPreviewIfDue(frame, now: now, interval: 0.5)
    }

    /// Видео-заглушка: частота на выходе и время подготовки кадра (среднее и худшее) раз в 5 с по реальным часам.
    func logPlaceholderTimings(frameTime: TimeInterval) {
        let uptime = ProcessInfo.processInfo.systemUptime
        if placeholderTimings.since == 0 {
            placeholderTimings.since = uptime
        }
        placeholderTimings.frames += 1
        placeholderTimings.total += frameTime
        placeholderTimings.worst = max(placeholderTimings.worst, frameTime)
        let elapsed = uptime - placeholderTimings.since
        guard elapsed >= 5 else {
            return
        }
        let message = String(format: "placeholder out %.1f fps, frame %.1f ms, worst %.1f ms",
                             Double(placeholderTimings.frames) / elapsed,
                             placeholderTimings.total / Double(placeholderTimings.frames) * 1000,
                             placeholderTimings.worst * 1000)
        pipelineLog.notice("\(message, privacy: .public)")
        placeholderTimings = PlaceholderTimings(since: uptime)
    }

    func emitPreviewIfDue(_ buffer: CVPixelBuffer, now: TimeInterval, interval: TimeInterval) {
        if let mirrored = previewSlot(now: now, interval: interval) {
            emitPreview(buffer, mirrored: mirrored)
        }
    }

    /// Пора ли превью: nil — нет, иначе зеркальное ли оно. Занимает слот.
    func previewSlot(now: TimeInterval, interval: TimeInterval) -> Bool? {
        lock.withLock { () -> Bool? in
            guard lockedWantsPreview, onPreview != nil, now - lastPreviewAt >= interval else {
                return nil
            }
            lastPreviewAt = now
            return lockedMirrorsPreview
        }
    }

    func emitPreview(_ buffer: CVPixelBuffer, mirrored: Bool) {
        guard let onPreview else {
            return
        }
        guard let image = PreviewImage.make(from: buffer, width: Self.previewWidth, height: Self.previewHeight,
                                            mirrored: mirrored) else {
            previewLog.error("preview image failed")
            return
        }
        onPreview(image)
    }

    /// Зеркальное превью из кадра до реакций и субтитров с ними поверх; nil — их нет или кадр затемняется или
    /// уходит в «Скоро вернусь» (тогда превью — отражённый кадр выхода целиком).
    func mirroredPreviewWithOverlays(_ buffer: CVPixelBuffer, sourceSize: CGSize) -> CGImage? {
        let now = clock()
        let live = lock.withLock { dimProgressLocked(now: now) == 0 && awayTarget == nil && awayProgressLocked(now: now) == 0 }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let reactions = self.reactions.flatMap { $0.isActive ? $0 : nil }
        let subtitles = self.subtitles.flatMap { $0.isVisible(width: width, height: height) ? $0 : nil }
        guard live, reactions != nil || subtitles != nil else {
            return nil
        }
        let outputSize = CGSize(width: width, height: height)
        return PreviewImage.make(from: buffer, width: Self.previewWidth, height: Self.previewHeight, mirrored: true) { context in
            reactions?.renderMirrored(in: context, outputSize: outputSize, sourceSize: sourceSize)
            subtitles?.renderPreview(in: context, outputSize: outputSize)
        }
    }
}
