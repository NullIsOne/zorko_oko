import CoreVideo
import Foundation
import os
import Vision
import ZorkoCore

/// Где голова человека в кадре по горизонтали — для луча микрофона «за мной». Лицо ищет Vision
/// (`VNDetectFaceRectanglesRequest`, самое крупное лицо) на своей очереди не чаще 10 раз в секунду,
/// кадр его не ждёт. Пока трекинг не нужен (`shouldTrack` false), Vision не запускается.
///
/// Стоит перед основным анализатором кадров (маска людей) и передаёт ему кадр дальше без изменений.
public final class HeadTracker: FrameAnalyzer, HeadDirectionProvider, @unchecked Sendable {
    /// Горизонтальный угол обзора цветной камеры Kinect, °.
    public static let horizontalFieldOfView = 62.0
    public static let minimumInterval: TimeInterval = 0.1
    /// Лица не видно дольше — угла нет.
    public static let staleAfter: TimeInterval = 1

    /// Кадр с камеры не зеркальный: человек, шагнувший вправо (со своей стороны), уходит в левую часть кадра.
    /// Если на устройстве луч пойдёт в другую сторону — поменять знак здесь.
    public static let imageToArraySign = -1.0

    private let next: FrameAnalyzer?
    private let queue = DispatchQueue(label: "zorko.headtracker", qos: .userInitiated)
    private let lock = NSLock()
    // Под `lock`.
    private var busy = false
    private var lastStartedAt: TimeInterval = -.infinity
    private var lastAngle: Double?
    private var lastSeenAt: TimeInterval = -.infinity
    private var lockedShouldTrack: @Sendable () -> Bool = { false }

    public init(next: FrameAnalyzer?) {
        self.next = next
    }

    /// Нужен ли трекинг сейчас (луч «за мной» у микрофонов Kinect). Задаёт приложение.
    public var shouldTrack: @Sendable () -> Bool {
        get { lock.withLock { lockedShouldTrack } }
        set { lock.withLock { lockedShouldTrack = newValue } }
    }

    public var headDegrees: Double? {
        lock.withLock {
            ProcessInfo.processInfo.systemUptime - lastSeenAt < Self.staleAfter ? lastAngle : nil
        }
    }

    public func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame {
        if shouldTrack() {
            track(frame.pixelBuffer)
        }
        return next?.analyze(frame, requirements: requirements) ?? frame
    }

    /// Угол по центру лица в кадре (0…1 слева направо).
    public static func degrees(faceCenterX: Double) -> Double {
        let halfWidth = tan(horizontalFieldOfView / 2 * .pi / 180)
        return imageToArraySign * atan((faceCenterX - 0.5) * 2 * halfWidth) * 180 / .pi
    }
}

// MARK: - Private

private extension HeadTracker {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "vision")

    func track(_ pixelBuffer: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let start = lock.withLock { () -> Bool in
            guard !busy, now - lastStartedAt >= Self.minimumInterval else {
                return false
            }
            busy = true
            lastStartedAt = now
            return true
        }
        guard start else {
            return
        }
        nonisolated(unsafe) let buffer = pixelBuffer
        queue.async { [weak self] in
            self?.detect(in: buffer)
        }
    }

    func detect(in pixelBuffer: CVPixelBuffer) {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        do {
            try handler.perform([request])
        } catch {
            Self.log.error("face detection failed: \(error.localizedDescription, privacy: .public)")
        }
        let largest = request.results?.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
        let angle = largest.map { Self.degrees(faceCenterX: Double($0.boundingBox.midX)) }
        lock.withLock {
            busy = false
            if let angle {
                lastAngle = angle
                lastSeenAt = ProcessInfo.processInfo.systemUptime
            }
        }
    }
}
