import Foundation
import Observation
import os
import ZorkoCore
import ZorkoGestures
import ZorkoVision

/// Сколько раз жест сработал и почему отсекался — счётчик окна «Эффекты» (Debug) за сеанс.
public struct GestureTally: Equatable, Sendable {
    public var label: String
    public var fired = 0
    public var rejected: [GestureBlock: Int] = [:]

    public init(label: String) {
        self.label = label
    }

    public var rejectedTotal: Int { rejected.values.reduce(0, +) }
}

/// Жесты в кадре: руки от `HandPoseAnalyzer` → `GestureRecognizer` → сработавшие жесты (`onEvent`).
/// Пока жесты выключены, анализатор не работает (требования без `.hands`), нагрузка как в 0.4.
/// Последний шаг распознавания — для превью «Скелет», срабатывания и отказы — в журнал `gestures` и счётчик.
@MainActor @Observable
public final class GestureController {
    public var settings: GestureSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.gestures = settings
            if settings.enabled != oldValue.enabled {
                Self.log.notice("gestures \(self.settings.enabled ? "on" : "off", privacy: .public)")
            }
            apply()
        }
    }

    /// Последний шаг распознавания (руки, зона, поза, удержание, причина отказа); nil — жесты выключены.
    public private(set) var lastStep: GestureStep?
    /// Срабатывания и отказы по жестам за сеанс, ключ — `GestureCandidate.label`.
    public private(set) var tallies: [String: GestureTally] = [:]

    /// Жест сработал.
    @ObservationIgnored public var onEvent: ((GestureEvent) -> Void)?
    /// Нужны ли руки от Vision (жесты включили или выключили).
    @ObservationIgnored public var onNeedsHandsChange: ((Bool) -> Void)?

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let analyzer: HandPoseAnalyzer?
    @ObservationIgnored private var recognizer: GestureRecognizer
    @ObservationIgnored private var lastTimingLogAt: TimeInterval = -.infinity

    /// `analyzer` — nil в тестах (наблюдения подаются через `observe`).
    public init(store: SettingsStore, analyzer: HandPoseAnalyzer?) {
        self.store = store
        self.analyzer = analyzer
        let settings = store.gestures
        self.settings = settings
        recognizer = GestureRecognizer(configuration: settings.configuration)
        analyzer?.onObservation = { [weak self] observation in
            // Через главную очередь, а не Task: распознавания приходят строго по порядку.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.observe(observation)
                }
            }
        }
    }

    /// Нужны ли руки от Vision.
    public var needsHands: Bool { settings.enabled }

    /// Результат распознавания рук (с очереди анализатора — уже на главном).
    public func observe(_ observation: HandsObservation) {
        guard settings.enabled else {
            return
        }
        let step = recognizer.process(observation)
        lastStep = step
        for event in step.events {
            tallies[event.candidate.label, default: GestureTally(label: event.candidate.label)].fired += 1
            let position = String(format: "%.2f, %.2f", event.candidate.position.x, event.candidate.position.y)
            Self.log.notice("fired \(event.candidate.label, privacy: .public) at \(position, privacy: .public)")
            onEvent?(event)
        }
        for rejection in step.rejections {
            tallies[rejection.candidate.label, default: GestureTally(label: rejection.candidate.label)]
                .rejected[rejection.reason, default: 0] += 1
            let duration = String(format: "%.2f s", rejection.duration)
            Self.log.notice("""
            rejected \(rejection.candidate.label, privacy: .public): \(rejection.reason.label, privacy: .public), \
            \(duration, privacy: .public)
            """)
        }
        logTimingIfDue(now: observation.time)
    }

    /// Сбросить счётчик сеанса.
    public func resetTallies() {
        tallies = [:]
    }
}

// MARK: - Private

private extension GestureController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")

    func apply() {
        recognizer.configuration = settings.configuration
        if !settings.enabled {
            lastStep = nil
            recognizer = GestureRecognizer(configuration: settings.configuration)
        }
        onNeedsHandsChange?(needsHands)
    }

    /// Раз в 5 с: сколько занимает распознавание рук (для замеров нагрузки).
    func logTimingIfDue(now: TimeInterval) {
        guard let analyzer, now - lastTimingLogAt >= 5 else {
            return
        }
        lastTimingLogAt = now
        let message = String(format: "hands vision %.1f ms", analyzer.averageMilliseconds)
        Self.log.notice("\(message, privacy: .public)")
    }
}
