import CoreGraphics
import Foundation
import Observation
import os
import ZorkoProcessing
import ZorkoVision

/// Куда отдать «Скоро вернусь». В приложении — `FramePipeline`, в тестах — фейк.
public protocol AwayTarget: AnyObject {
    func setAway(_ media: PlaceholderMedia?)
}

extension FramePipeline: AwayTarget {}

/// Здесь человек или отошёл. Отошёл — собеседники видят заглушку «Скоро вернусь»; микрофон не трогается.
public enum PresenceState: Equatable, Sendable {
    case here
    case away(PresenceReason)

    public var isAway: Bool {
        self != .here
    }
}

public enum PresenceReason: String, Sendable {
    /// Никого в кадре дольше задержки.
    case automatic
    /// Кнопка «Я отошёл».
    case manual
}

/// «Скоро вернусь»: «ушёл» — после `awayDelay` секунд без человека в кадре (по `PresenceDetector`),
/// «вернулся» — через `returnAfter` уверенного присутствия. Гистерезис: короткие провалы распознавания
/// (наклон, поворот) не уводят, одиночное «есть» во время отсутствия не возвращает. Кнопка «Я отошёл» —
/// ручной режим: автоматика его не перебивает, пока человек не уйдёт и не вернётся (или не нажмёт «Я здесь»).
/// Если камеры нет вовсе, конвейер показывает заглушку «камеры нет» — она важнее.
///
/// Время — по часам детектора (`systemUptime`), в тестах подставное.
@MainActor @Observable
public final class PresenceController {
    public private(set) var state = PresenceState.here
    /// Рамка человека или лица из последнего распознавания (0…1, начало слева сверху) — отладочный слой превью.
    public private(set) var lastBox: CGRect?
    /// Через сколько секунд сработает переход (отладочный слой); nil — ничего не ждём.
    public private(set) var secondsToTransition: TimeInterval?

    @ObservationIgnored private let target: any AwayTarget
    @ObservationIgnored private let placeholders: PlaceholderController
    @ObservationIgnored private let detector: PresenceDetector?
    @ObservationIgnored private let clock: () -> TimeInterval
    /// Последний раз человек был в кадре.
    @ObservationIgnored private var lastPresentAt: TimeInterval
    /// С какого момента человек в кадре без перерыва; nil — сейчас его нет.
    @ObservationIgnored private var presentSince: TimeInterval?
    /// В ручном режиме человек уже уходил (дальше его возвращение снимает ручной режим).
    @ObservationIgnored private var leftDuringManual = false
    @ObservationIgnored private var wasAutomatic = false

    /// Уверенное присутствие для возвращения, с.
    public static let returnAfter: TimeInterval = 1
    /// Отсутствие, после которого ручной режим может сняться возвращением, с.
    public static let manualLeaveAfter: TimeInterval = 2

    /// `detector` — nil в тестах (наблюдения подаются через `observe`).
    public init(target: any AwayTarget, placeholders: PlaceholderController, detector: PresenceDetector?,
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.target = target
        self.placeholders = placeholders
        self.detector = detector
        self.clock = clock
        lastPresentAt = clock()
        detector?.onObservation = { [weak self] observation in
            Task { @MainActor in
                self?.observe(observation)
            }
        }
        settingsChanged()
    }

    /// Задержка «ушёл», с.
    public var awayDelay: TimeInterval {
        placeholders.settings.awayDelay
    }

    /// Автоматика включена.
    public var isAutomatic: Bool {
        placeholders.settings.autoAway
    }

    /// Настройки заглушек изменились: детектор работает, только пока включена автоматика.
    public func settingsChanged() {
        detector?.isEnabled = isAutomatic
        let now = clock()
        if !isAutomatic, state == .away(.automatic) {
            change(to: .here, why: "automation off", now: now)
        }
        if isAutomatic, !wasAutomatic {
            // Автоматику только что включили: полную задержку отсчитываем с этого момента.
            lastPresentAt = now
            presentSince = nil
        }
        wasAutomatic = isAutomatic
        if state.isAway {
            target.setAway(placeholders.media(for: .away))
        }
    }

    /// Кнопка «Я отошёл / Я здесь».
    public func toggleManual() {
        let now = clock()
        if state.isAway {
            change(to: .here, why: "manual", now: now)
            // Автоматика заново ждёт полную задержку.
            lastPresentAt = now
        } else {
            leftDuringManual = false
            change(to: .away(.manual), why: "manual", now: now)
        }
    }

    /// Результат распознавания (с очереди детектора — уже на главном).
    public func observe(_ observation: PresenceDetector.Observation) {
        let now = observation.time
        lastBox = observation.box
        if observation.present {
            lastPresentAt = now
            presentSince = presentSince ?? now
        } else {
            presentSince = nil
        }
        evaluate(now: now)
    }

}

extension PresenceController: AwayToggling {}

// MARK: - Private

private extension PresenceController {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "presence")

    func evaluate(now: TimeInterval) {
        guard isAutomatic else {
            secondsToTransition = nil
            return
        }
        let absent = now - lastPresentAt
        let present = presentSince.map { now - $0 } ?? 0
        switch state {
        case .here:
            if absent >= awayDelay {
                change(to: .away(.automatic), why: String(format: "no person %.0f s", absent), now: now)
                secondsToTransition = nil
            } else {
                secondsToTransition = presentSince == nil ? awayDelay - absent : nil
            }
        case .away(.automatic):
            if present >= Self.returnAfter {
                change(to: .here, why: "person back", now: now)
                secondsToTransition = nil
            } else {
                secondsToTransition = presentSince == nil ? nil : Self.returnAfter - present
            }
        case .away(.manual):
            if absent >= Self.manualLeaveAfter {
                leftDuringManual = true
            }
            if leftDuringManual, present >= Self.returnAfter {
                change(to: .here, why: "person back after manual", now: now)
            }
            secondsToTransition = nil
        }
    }

    func change(to newState: PresenceState, why: String, now _: TimeInterval) {
        guard newState != state else {
            return
        }
        Self.log.notice("presence \(String(describing: self.state), privacy: .public) → \(String(describing: newState), privacy: .public): \(why, privacy: .public)")
        state = newState
        target.setAway(newState.isAway ? placeholders.media(for: .away) : nil)
    }
}
