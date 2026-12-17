import Foundation

/// Когда включать и выключать ночной режим. Чистая логика: события на входе, команды на выходе, время
/// передаётся явно — поэтому вся автоматика проверяется тестами без Kinect и таймеров.
///
/// **Темнеет** (Kinect в цвете): яркость цветного кадра приходит из конвейера ~2 раза в секунду.
/// Ниже `darkThreshold` дольше `delay` — подсказка «Темно — включить ночной режим?», а с автопереключением —
/// сразу ночной режим. Выше `brightThreshold` — подсказка уходит (зазор между порогами против дребезга).
///
/// **Светлеет** (Kinect в ИК): цветного кадра нет, а ИК-картинка о свете не говорит — светодиодные лампы
/// почти не дают инфракрасного, а автоэкспозиции ИК у libfreenect нет. Поэтому раз в `sampleInterval`
/// Kinect на долю секунды переключается в цвет и меряет яркость (в звонке на ~0,5 с замирает последний кадр).
/// Светло — через `delay` второй замер для подтверждения, и если всё ещё светло — ночной режим выключается.
/// Замеры идут, только пока включено автопереключение: без него ничего не замирает.
public struct NightAutomation: Equatable, Sendable {
    public struct Context: Equatable, Sendable {
        public var autoSwitch: Bool
        public var nightMode: Bool
        /// Источник — Kinect (ночной режим и замер цветом есть только у него).
        public var isKinect: Bool
        public var isInfrared: Bool

        public init(autoSwitch: Bool, nightMode: Bool, isKinect: Bool, isInfrared: Bool) {
            self.autoSwitch = autoSwitch
            self.nightMode = nightMode
            self.isKinect = isKinect
            self.isInfrared = isInfrared
        }
    }

    public enum Command: Equatable, Sendable {
        case showDarkHint
        case hideDarkHint
        case turnNightOn
        case turnNightOff
        case sampleColor
    }

    /// Переходы для журнала: по ним владелец сверяет свои проверки.
    public enum Transition: Equatable, Sendable {
        case darkStarted
        case darkEnded
        case brightCandidate
        case brightConfirmed
        case brightRejected
        case sampleFailed
    }

    public static let darkThreshold = 0.12
    public static let brightThreshold = 0.18
    /// Сколько должно держаться «темно» (и между двумя «светлыми» замерами).
    public static let delay: TimeInterval = 3
    /// Как часто в ночном режиме мерить яркость цветом.
    public static let sampleInterval: TimeInterval = 30
    /// Замер не вернулся за это время — считаем неудачным.
    public static let sampleTimeout: TimeInterval = 5

    public private(set) var darkHint = false
    public private(set) var lastTransition: Transition?

    private var darkSince: TimeInterval?
    private var nextSampleAt: TimeInterval?
    private var sampleStartedAt: TimeInterval?
    private var brightSamples = 0

    public init() {}

    /// Яркость цветного кадра (Kinect в цвете).
    public mutating func colorBrightness(_ value: Double, context: Context, now: TimeInterval) -> [Command] {
        guard context.isKinect, !context.isInfrared, !context.nightMode else {
            return resetDark()
        }
        if value >= Self.brightThreshold {
            return resetDark()
        }
        guard value < Self.darkThreshold else {
            return []
        }
        if darkSince == nil {
            darkSince = now
            lastTransition = .darkStarted
        }
        guard let since = darkSince, now - since >= Self.delay else {
            return []
        }
        if context.autoSwitch {
            darkSince = nil
            darkHint = false
            return [.turnNightOn]
        }
        guard !darkHint else {
            return []
        }
        darkHint = true
        return [.showDarkHint]
    }

    /// Сменился источник или режим: подсказка «Темно» имеет смысл только с Kinect в цвете без ночного режима.
    public mutating func contextChanged(_ context: Context) -> [Command] {
        guard context.isKinect, !context.isInfrared, !context.nightMode else {
            return resetDark()
        }
        return []
    }

    /// Ночной режим включили (руками или автоматически): первый замер цветом — через `sampleInterval`.
    public mutating func nightTurnedOn(now: TimeInterval) -> [Command] {
        nextSampleAt = now + Self.sampleInterval
        sampleStartedAt = nil
        brightSamples = 0
        let hide: [Command] = darkHint ? [.hideDarkHint] : []
        darkHint = false
        darkSince = nil
        return hide
    }

    /// Раз в секунду: не пора ли мерить яркость цветом.
    public mutating func tick(context: Context, now: TimeInterval) -> [Command] {
        guard context.autoSwitch, context.nightMode, context.isKinect, context.isInfrared else {
            sampleStartedAt = nil
            brightSamples = 0
            return []
        }
        if let started = sampleStartedAt {
            guard now - started > Self.sampleTimeout else {
                return []
            }
            return colorSample(nil, context: context, now: now)
        }
        let due = nextSampleAt ?? now + Self.sampleInterval
        nextSampleAt = due
        guard now >= due else {
            return []
        }
        sampleStartedAt = now
        return [.sampleColor]
    }

    /// Результат замера цветом; nil — не удался.
    public mutating func colorSample(_ value: Double?, context: Context, now: TimeInterval) -> [Command] {
        sampleStartedAt = nil
        guard let value else {
            lastTransition = .sampleFailed
            nextSampleAt = now + Self.sampleInterval
            return []
        }
        guard context.nightMode, value >= Self.brightThreshold else {
            if brightSamples > 0 {
                lastTransition = .brightRejected
            }
            brightSamples = 0
            nextSampleAt = now + Self.sampleInterval
            return []
        }
        brightSamples += 1
        guard brightSamples >= 2 else {
            lastTransition = .brightCandidate
            nextSampleAt = now + Self.delay
            return []
        }
        lastTransition = .brightConfirmed
        brightSamples = 0
        nextSampleAt = nil
        return [.turnNightOff]
    }
}

// MARK: - Private

private extension NightAutomation {
    mutating func resetDark() -> [Command] {
        if darkSince != nil {
            lastTransition = .darkEnded
        }
        darkSince = nil
        guard darkHint else {
            return []
        }
        darkHint = false
        return [.hideDarkHint]
    }
}
