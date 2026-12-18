import Foundation
import ZorkoCore

/// Источник звука: микрофон Mac, гарнитура, вебка, позже Kinect (`ZvonkoInputKinect`). Повторы запуска
/// и ожидание устройства делает сам источник, наружу — только состояние.
public protocol AudioSource: AnyObject, Sendable {
    func start(handler: AudioCaptureHandler)
    func stop()
}

/// Куда источник отдаёт звук и состояние. Вызывается на потоке источника: звук нельзя задерживать,
/// получатель не блокируется и не ходит на главный поток синхронно.
public struct AudioCaptureHandler: Sendable {
    public let chunk: @Sendable (AudioChunk) -> Void
    public let state: @Sendable (CaptureState) -> Void
    /// Какой формат реально пришёл от устройства (для панели); вызывается при каждом запуске.
    public let format: @Sendable (AudioInputFormat) -> Void

    public init(chunk: @escaping @Sendable (AudioChunk) -> Void,
                state: @escaping @Sendable (CaptureState) -> Void,
                format: @escaping @Sendable (AudioInputFormat) -> Void = { _ in }) {
        self.chunk = chunk
        self.state = state
        self.format = format
    }
}

/// Устройство и формат, с которыми источник запустился.
public struct AudioInputFormat: Sendable, Equatable {
    public let deviceName: String
    /// UID устройства Core Audio (для системной громкости микрофона); nil — не устройство macOS (Kinect).
    public let deviceUID: String?
    public let channelCount: Int
    public let sampleRate: Double

    public init(deviceName: String, deviceUID: String? = nil, channelCount: Int, sampleRate: Double) {
        self.deviceName = deviceName
        self.deviceUID = deviceUID
        self.channelCount = channelCount
        self.sampleRate = sampleRate
    }

    /// «1 канал · 48 кГц».
    public var summary: String {
        let khz = sampleRate / 1000
        let rate = khz == khz.rounded() ? String(format: "%.0f", khz) : String(format: "%.1f", khz)
        return "\(Self.channelsText(channelCount)) · \(rate) кГц"
    }

    static func channelsText(_ count: Int) -> String {
        let mod10 = count % 10, mod100 = count % 100
        if mod10 == 1, mod100 != 11 {
            return "\(count) канал"
        }
        if (2 ... 4).contains(mod10), !(12 ... 14).contains(mod100) {
            return "\(count) канала"
        }
        return "\(count) каналов"
    }
}
