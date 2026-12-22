import CoreGraphics
import CoreVideo
import Foundation
import Observation
import os
import VideoToolbox
import ZorkoCore

/// Кадр Kinect-датчика для врезки превью «Скелет», пока в звонок идёт вебка: точки Kinect с превью вебки
/// не совпадают, а на его собственном кадре видно, где руки относительно датчика. Картинка уменьшается
/// до `width` не чаще раза в `interval` и только пока врезка показана — иначе датчик ничего лишнего не делает.
@MainActor @Observable
public final class SensorPreview {
    /// Не чаще раза в столько секунд.
    public nonisolated static let interval = 0.2
    /// Ширина картинки, пиксели.
    public nonisolated static let width = 240

    /// Последний кадр датчика; nil — врезка не показана или кадров ещё нет.
    public private(set) var image: CGImage?

    /// Показана ли врезка.
    public var isWanted = false {
        didSet {
            let wanted = isWanted
            state.withLock { $0.wanted = wanted }
            if !wanted {
                image = nil
            }
        }
    }

    @ObservationIgnored private nonisolated let state = OSAllocatedUnfairLock(initialState: State())
    @ObservationIgnored private nonisolated let clock: @Sendable () -> TimeInterval

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    public init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    /// Кадр датчика (с потока устройства). Уменьшается здесь же, на главный уходит только картинка.
    public nonisolated func offer(_ frame: VideoFrame) {
        let now = clock()
        let due = state.withLock { state -> Bool in
            guard state.wanted, now - state.lastAt >= Self.interval else {
                return false
            }
            state.lastAt = now
            return true
        }
        guard due, let thumbnail = Self.thumbnail(frame.pixelBuffer) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isWanted else {
                    return
                }
                self.image = thumbnail.image
            }
        }
    }

    /// Уменьшенная копия кадра шириной `width`.
    nonisolated static func thumbnail(_ buffer: CVPixelBuffer) -> Thumbnail? {
        var full: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &full)
        guard let full, full.width > 0 else {
            return nil
        }
        let height = max(full.height * width / full.width, 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return nil
        }
        context.interpolationQuality = .low
        context.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map(Thumbnail.init)
    }

    /// Готовая картинка не меняется — её можно передать на главный поток.
    struct Thumbnail: @unchecked Sendable {
        let image: CGImage
    }
}

// MARK: - Private

private extension SensorPreview {
    struct State {
        var wanted = false
        var lastAt = -Double.infinity
    }
}
