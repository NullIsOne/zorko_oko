@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
import ZorkoCore

/// Что видят собеседники вместо живого кадра: стандартная карточка, своя картинка или своё видео по кругу.
public enum PlaceholderSource: Codable, Equatable, Sendable {
    case standard
    /// Копия в Application Support (путь к ней).
    case image(path: String)
    case video(path: String)

    public var path: String? {
        switch self {
        case .standard: nil
        case .image(let path), .video(let path): path
        }
    }
}

/// Кадры заглушки для выхода. Картинка (PNG, JPEG, HEIC) считается один раз и кешируется под формат; видео
/// (MOV, MP4) читается `AVAssetReader` кадр за кадром по времени выхода и идёт по кругу, звук не используется.
/// Видео декодируется, только пока заглушку показывают (`stop()` освобождает чтение). Кадры вписываются
/// в выходной формат целиком с сохранением пропорций (`FrameGeometry.aspectFitRect`), поля — фон стандартной
/// карточки. Файл не читается — стандартная карточка и `failure`.
///
/// Вызывать с одной очереди (очередь таймера конвейера); `failure` — с любой.
public final class PlaceholderMedia: @unchecked Sendable {
    private static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "placeholder")

    private let lock = NSLock()
    private let renderer = FrameRenderer()
    private var lockedFailure: String?
    private var cachedCard: (format: OutputFormat, buffer: CVPixelBuffer)?
    private var cachedImage: (format: OutputFormat, buffer: CVPixelBuffer)?
    private var image: CVPixelBuffer?
    private var video: VideoLoop?

    public let source: PlaceholderSource
    /// Текст стандартной карточки.
    public let card: FramePipeline.Placeholder

    /// Нейтральная карточка без технических подробностей — по умолчанию вместо камеры.
    public static let neutralCard = FramePipeline.Placeholder(title: "Видео на паузе", subtitle: "")
    /// Частота кадров видео-заглушки на выходе.
    public static let frameRate = 30.0
    /// Видео больше этого — подсказка: такой файл долго копировать и держать.
    public static let maxVideoBytes = 100 * 1024 * 1024
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    /// Картинка уменьшается до этой стороны при чтении: больше выходу (до 1080p) не нужно.
    static let maxImageSide = 1920

    public init(source: PlaceholderSource = .standard, card: FramePipeline.Placeholder = PlaceholderMedia.neutralCard) {
        self.source = source
        self.card = card
        switch source {
        case .standard:
            break
        case .image(let path):
            image = Self.loadImage(URL(fileURLWithPath: path))
            if image == nil {
                fail("Картинка не читается — показываем стандартную заглушку")
            }
        case .video(let path):
            video = VideoLoop(url: URL(fileURLWithPath: path))
            if video == nil {
                fail("Видео не читается — показываем стандартную заглушку")
            }
        }
    }

    /// Почему вместо своего файла стандартная карточка; nil — всё в порядке.
    public var failure: String? {
        lock.withLock { lockedFailure }
    }

    /// Кадры меняются со временем (видео): их нужно слать с частотой выхода.
    public var isAnimated: Bool {
        video != nil
    }

    /// Кадр заглушки на момент `now` (секунды, как `systemUptime`).
    public func frame(format: OutputFormat, now: TimeInterval) -> CVPixelBuffer? {
        if let video {
            if let frame = video.frame(at: now), let rendered = fitted(frame, format) {
                return rendered
            }
            if video.isBroken {
                self.video = nil
                fail("Видео не читается — показываем стандартную заглушку")
            }
        }
        if let image {
            if let cachedImage, cachedImage.format == format {
                return cachedImage.buffer
            }
            if let rendered = fitted(image, format) {
                cachedImage = (format, rendered)
                return rendered
            }
        }
        if let cachedCard, cachedCard.format == format {
            return cachedCard.buffer
        }
        let buffer = PlaceholderImage.make(title: card.title, subtitle: card.subtitle, format: format)
        if let buffer {
            cachedCard = (format, buffer)
        }
        return buffer
    }

    /// Заглушку больше не показывают: видео перестаёт декодироваться и в следующий раз начнётся сначала.
    public func stop() {
        video?.stop()
    }

    /// Тип своего файла по расширению; nil — не картинка и не видео.
    public static func source(forFileAt url: URL) -> PlaceholderSource? {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) {
            return .image(path: url.path)
        }
        if videoExtensions.contains(ext) {
            return .video(path: url.path)
        }
        return nil
    }

    public enum ValidationError: LocalizedError, Equatable {
        case unsupported
        case unreadable
        case tooLarge(megabytes: Int)

        public var errorDescription: String? {
            switch self {
            case .unsupported:
                "Подходят картинки PNG, JPEG, HEIC и видео MOV, MP4"
            case .unreadable:
                "Файл не читается"
            case .tooLarge(let megabytes):
                "Видео \(megabytes) МБ — слишком большое, возьмите до \(PlaceholderMedia.maxVideoBytes / 1024 / 1024) МБ"
            }
        }
    }

    /// Проверка своего файла до копирования: тип, размер видео, читается ли.
    public static func validate(_ url: URL) throws -> PlaceholderSource {
        guard let source = source(forFileAt: url) else {
            throw ValidationError.unsupported
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes?[.size] as? Int, FileManager.default.isReadableFile(atPath: url.path) else {
            throw ValidationError.unreadable
        }
        switch source {
        case .standard:
            break
        case .image:
            guard loadImage(url) != nil else {
                throw ValidationError.unreadable
            }
        case .video:
            guard size <= maxVideoBytes else {
                throw ValidationError.tooLarge(megabytes: size / 1024 / 1024)
            }
            guard let loop = VideoLoop(url: url), loop.frame(at: 0) != nil else {
                throw ValidationError.unreadable
            }
            loop.stop()
        }
        return source
    }
}

// MARK: - Private

private extension PlaceholderMedia {
    func fitted(_ frame: CVPixelBuffer, _ format: OutputFormat) -> CVPixelBuffer? {
        renderer.renderFitted(frame, to: format, background: PlaceholderImage.background)
    }

    func fail(_ message: String) {
        Self.log.error("\(message, privacy: .public): \(self.source.path ?? "", privacy: .private)")
        lock.withLock { lockedFailure = message }
    }

    /// Картинка в BGRA не больше `maxImageSide` по большей стороне.
    static func loadImage(_ url: URL) -> CVPixelBuffer? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let buffer = PixelBufferPool(width: image.width, height: image.height).make()
        else {
            return nil
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        else {
            return nil
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}

/// Видео по кругу: кадры по времени от первого показа, после конца — снова с первого. Читает по порядку
/// (`AVAssetReader`), пропуская кадры, время которых уже прошло; длина круга известна после первого прохода.
/// Не потокобезопасен.
final class VideoLoop {
    typealias Frame = (time: TimeInterval, buffer: CVPixelBuffer)

    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// Время первого показа (по часам вызывающего); nil — не показывается.
    private var startedAt: TimeInterval?
    /// Начало текущего круга от первого показа, с.
    private var loopStart: TimeInterval = 0
    private var current: Frame?
    private var next: Frame?
    /// Длительность последнего прочитанного кадра, с: из сэмпла, а если её нет — шаг между кадрами.
    private var lastDuration: TimeInterval = 1.0 / 30
    /// Время последнего прочитанного кадра, с.
    private var lastTime: TimeInterval?

    /// Длина круга, с (известна после первого прохода).
    private(set) var length: TimeInterval?
    /// Файл перестал читаться.
    private(set) var isBroken = false

    init?(url: URL) {
        asset = AVURLAsset(url: url)
        guard let track = Self.loadVideoTrack(asset) else {
            return nil
        }
        self.track = track
    }

    /// Кадр на момент `now`; первый вызов после `stop()` начинает круг сначала.
    func frame(at now: TimeInterval) -> CVPixelBuffer? {
        let started = startedAt ?? now
        startedAt = started
        let elapsed = max(now - started, 0)
        if let length, length > 0 {
            // Длина известна: круг по остатку (без чтения пропущенных кругов после долгой паузы).
            let start = (elapsed / length).rounded(.down) * length
            if reader == nil || start != loopStart {
                loopStart = start
                guard restart() else {
                    return nil
                }
            }
        } else if reader == nil {
            guard restart() else {
                return nil
            }
        }
        while true {
            let position = elapsed - loopStart
            if let upcoming = next {
                guard upcoming.time <= position else {
                    break
                }
                current = upcoming
                next = read()
                continue
            }
            // Кадры кончились: круг закончится после последнего кадра.
            let end = (current?.time ?? 0) + lastDuration
            guard position >= end, end > 0 else {
                break
            }
            length = length ?? end
            loopStart += end
            guard restart() else {
                return nil
            }
        }
        return current?.buffer
    }

    func stop() {
        reader?.cancelReading()
        reader = nil
        output = nil
        current = nil
        next = nil
        startedAt = nil
        loopStart = 0
    }
}

private extension VideoLoop {
    /// Чтение с начала: первый кадр сразу текущий.
    func restart() -> Bool {
        reader?.cancelReading()
        let settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        guard let reader = try? AVAssetReader(asset: asset) else {
            isBroken = true
            return false
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            isBroken = true
            return false
        }
        reader.add(output)
        guard reader.startReading() else {
            isBroken = true
            return false
        }
        self.reader = reader
        self.output = output
        lastTime = nil
        current = read()
        next = read()
        if current == nil {
            isBroken = true
        }
        return current != nil
    }

    func read() -> Frame? {
        guard let sample = output?.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) else {
            return nil
        }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        let duration = CMSampleBufferGetDuration(sample).seconds
        if duration.isFinite, duration > 0 {
            lastDuration = duration
        } else if let lastTime, time > lastTime {
            lastDuration = time - lastTime
        }
        lastTime = time
        return (time, buffer)
    }

    static let loadTimeout: DispatchTimeInterval = .seconds(10)

    /// Дорожка видео (загрузка с обработчиком: ждать на потоке AVFoundation безопасно и из пула задач).
    static func loadVideoTrack(_ asset: AVURLAsset) -> AVAssetTrack? {
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: AVAssetTrack?
        asset.loadTracks(withMediaType: .video) { tracks, _ in
            result = tracks?.first
            semaphore.signal()
        }
        // Не ждём вечно: файл, который AVFoundation не открыл за `loadTimeout`, считается нечитаемым.
        guard semaphore.wait(timeout: .now() + loadTimeout) == .success else {
            return nil
        }
        return result
    }
}
