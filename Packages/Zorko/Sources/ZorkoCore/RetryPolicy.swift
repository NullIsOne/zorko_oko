import Foundation

/// Повторы запуска потока и сторож кадров (уроки этапа 0.0: Kinect поднимается со 2–3 попытки).
public struct RetryPolicy: Sendable, Equatable {
    /// Задержки перед повторными попытками (перед первой — без задержки).
    public var quickDelays: [TimeInterval]
    /// После стольких неудач подряд считаем, что устройства нет, и опрашиваем реже.
    public var maxQuickAttempts: Int { quickDelays.count + 1 }
    public var devicePollInterval: TimeInterval
    /// Нет кадров столько секунд при работающем потоке — перезапуск.
    public var stallTimeout: TimeInterval
    /// Первый кадр после старта ждём дольше.
    public var startupTimeout: TimeInterval

    public init(quickDelays: [TimeInterval] = [0.5, 1, 2],
                devicePollInterval: TimeInterval = 2,
                stallTimeout: TimeInterval = 2,
                startupTimeout: TimeInterval = 3) {
        self.quickDelays = quickDelays
        self.devicePollInterval = devicePollInterval
        self.stallTimeout = stallTimeout
        self.startupTimeout = startupTimeout
    }

    public static let kinect = RetryPolicy()

    /// Сколько ждать перед попыткой номер `attempt` (с 1), если до неё подряд не удалось `attempt - 1` раз.
    public func delay(beforeAttempt attempt: Int) -> TimeInterval {
        guard attempt > 1 else {
            return 0
        }
        let index = attempt - 2
        return index < quickDelays.count ? quickDelays[index] : devicePollInterval
    }

    /// После скольких неудач показывать «ждём устройство».
    public func isWaitingForDevice(beforeAttempt attempt: Int) -> Bool {
        attempt > maxQuickAttempts
    }

    /// Встал ли поток: `startedAt` — время старта, `lastFrameAt` — время последнего кадра (nil — кадров не было).
    public func isStalled(now: TimeInterval, startedAt: TimeInterval, lastFrameAt: TimeInterval?) -> Bool {
        if let lastFrameAt {
            return now - lastFrameAt > stallTimeout
        }
        return now - startedAt > startupTimeout
    }
}
