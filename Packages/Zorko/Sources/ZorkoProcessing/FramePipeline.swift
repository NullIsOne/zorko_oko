import CoreGraphics
import CoreMedia
import Foundation
import os
import ZorkoCore

private let previewLog = Logger(subsystem: "io.github.nullisone.zorkooko", category: "preview")

/// Кадр источника → выходной формат → виртуальная камера (FrameSink) и превью в панели.
/// Пока источник не даёт кадров, шлёт свою заглушку с причиной (камера отключена и т. п.).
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

        public init(fps: Double, inputWidth: Int, inputHeight: Int) {
            self.fps = fps
            self.inputWidth = inputWidth
            self.inputHeight = inputHeight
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

    private let lock = NSLock()
    private let renderer = FrameRenderer()
    private let timerQueue = DispatchQueue(label: "zorko.pipeline.timer")
    private var timer: DispatchSourceTimer?

    // Под `lock`.
    private var format: OutputFormat
    private var placeholder: Placeholder?
    private var cachedPlaceholder: CachedPlaceholder?
    private var lastFrameAt: TimeInterval = 0
    private var lastPreviewAt: TimeInterval = 0
    private var frameTimes: [TimeInterval] = []
    private var inputWidth = 0
    private var inputHeight = 0

    // Только на `timerQueue`.
    private var lastSinkCheckAt: TimeInterval = 0
    private var sinkConnected = false
    private var outputInUse: Bool?
    private var outputInUseReported = false

    public init(sink: FrameSink) {
        self.sink = sink
        self.format = sink.formats[0]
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

    public func push(_ frame: VideoFrame) {
        let now = ProcessInfo.processInfo.systemUptime
        let output = lock.withLock { () -> CVPixelBuffer? in
            lastFrameAt = now
            frameTimes.append(now)
            inputWidth = frame.width
            inputHeight = frame.height
            return renderer.render(frame.pixelBuffer, to: format)
        }
        guard let output else {
            return
        }
        sink.send(output, time: frame.time)
        emitPreviewIfDue(output, now: now, interval: 0.1)
    }

    /// Проход таймера (5 раз в секунду): частота кадров, заглушка, подключение к камере.
    /// Открыт для тестов, чтобы не ждать таймер.
    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        checkSinkConnection(now: now)
        let (stats, placeholderFrame) = lock.withLock { () -> (Stats, CVPixelBuffer?) in
            frameTimes.removeAll { now - $0 > 1 }
            guard let placeholder, now - lastFrameAt > 0.5 else {
                return (Stats(fps: Double(frameTimes.count), inputWidth: inputWidth, inputHeight: inputHeight), nil)
            }
            return (Stats(fps: 0, inputWidth: 0, inputHeight: 0), placeholderBufferLocked(placeholder))
        }
        onStats?(stats)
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
            guard now - lastPreviewAt >= interval else {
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
