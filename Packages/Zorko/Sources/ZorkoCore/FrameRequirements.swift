/// Что нужно эффектам кроме самих пикселей. По этому набору приложение включает поток глубины Kinect
/// и распознавание Vision: без эффектов нагрузка как в 0.1.
public struct FrameRequirements: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Глубина Kinect (`VideoFrame.depth`).
    public static let depth = FrameRequirements(rawValue: 1 << 0)
    /// Маска людей от Vision (`VideoFrame.personMask`).
    public static let personMask = FrameRequirements(rawValue: 1 << 1)
    /// В маске только самый крупный человек («невидимая стена» без глубины).
    public static let largestPersonOnly = FrameRequirements(rawValue: 1 << 2)
    /// Глаза и рот (`VideoFrame.face`) для мягкой приватности.
    public static let faceLandmarks = FrameRequirements(rawValue: 1 << 3)
    /// Руки и плечи (`VideoFrame.hands`, `VideoFrame.body`) для жестов.
    public static let hands = FrameRequirements(rawValue: 1 << 4)
    /// Мимика и поворот головы (`VideoFrame.avatarRig`) для аватара.
    public static let avatarRig = FrameRequirements(rawValue: 1 << 5)
}

/// Шаг конвейера до обработки: добавляет к кадру то, что требуют эффекты (маску Vision).
/// Протокол в ZorkoCore, реализация в ZorkoVision, конвейер в ZorkoProcessing — модули друг о друге не знают.
public protocol FrameAnalyzer: AnyObject, Sendable {
    /// Вызывается на потоке обработки, по кадру за раз.
    func analyze(_ frame: VideoFrame, requirements: FrameRequirements) -> VideoFrame
}
