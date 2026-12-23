import Foundation
import Observation
import os
import ZorkoCore
import ZorkoGestures
import ZorkoProcessing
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
            if settings.reactionStyle != oldValue.reactionStyle {
                onReactionStyleChange?(settings.reactionStyle)
            }
            apply()
        }
    }

    /// Последний шаг распознавания (руки, зона, поза, удержание, причина отказа); nil — жесты выключены.
    public private(set) var lastStep: GestureStep?
    /// Срабатывания и отказы по жестам за сеанс, ключ — `GestureCandidate.label`.
    public private(set) var tallies: [String: GestureTally] = [:]
    /// Идёт «Запись жестов для разбора»: сколько секунд записано; nil — не идёт.
    public private(set) var recordedSeconds: Double?

    /// Жест сработал.
    @ObservationIgnored public var onEvent: ((GestureEvent) -> Void)?
    /// Каждый шаг распознавания — для рисования и предмета на ладони.
    @ObservationIgnored public var onStep: ((GestureStep) -> Void)?
    /// Нужны ли руки от Vision (жесты включили или выключили).
    @ObservationIgnored public var onNeedsHandsChange: ((Bool) -> Void)?
    /// Сменились шрифт или цвет цифр счёта.
    @ObservationIgnored public var onReactionStyleChange: ((ReactionStyle) -> Void)?
    /// Идёт ли рисование: тогда предмет на ладони не появляется.
    @ObservationIgnored public var isDrawing: () -> Bool = { false }

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let analyzer: HandPoseAnalyzer?
    /// Работает ли микрофон: тогда хлопок подтверждается пиком звука.
    @ObservationIgnored private let soundAvailable: () -> Bool
    /// Резкие пики звука (часы хоста) за последние `soundMemory` секунд.
    @ObservationIgnored private var soundOnsets: [Double] = []
    @ObservationIgnored private var recognizer: GestureRecognizer
    @ObservationIgnored private var lastTimingLogAt: TimeInterval = -.infinity
    @ObservationIgnored private var recorder: GestureRecorder?
    /// Ладонь лежит, но не годится для предмета: с какого момента, почему и записано ли в журнал.
    @ObservationIgnored private var palmBlock: (reason: GestureBlock, start: Double, logged: Bool)?

    /// Сколько помнить пики звука, с.
    public static let soundMemory = 2.0

    /// `analyzer` — nil в тестах (наблюдения подаются через `observe`); `soundAvailable` — работает ли микрофон.
    public init(store: SettingsStore, analyzer: HandPoseAnalyzer?, soundAvailable: @escaping () -> Bool = { false }) {
        self.store = store
        self.analyzer = analyzer
        self.soundAvailable = soundAvailable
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

    /// Резкий пик звука (хлопок, стук) от микрофона — время начала по часам хоста.
    public func noteSoundOnset(_ time: TimeInterval) {
        soundOnsets.append(time)
        soundOnsets.removeAll { time - $0 > Self.soundMemory }
    }

    /// Результат распознавания рук (с очереди анализатора — уже на главном). Пики звука прикладываются к наблюдению
    /// (и попадают в запись жестов), если микрофон работает.
    public func observe(_ observation: HandsObservation) {
        guard settings.enabled else {
            return
        }
        var observation = observation
        if observation.sound == nil, soundAvailable() {
            observation.sound = SoundCue(onsets: soundOnsets.filter { abs(observation.time - $0) <= Self.soundMemory })
        }
        recognizer.carriesItems = !isDrawing()
        let step = recognizer.process(observation)
        lastStep = step
        onStep?(step)
        if recorder != nil {
            recorder?.append(observation, step: step)
            recordedSeconds = recorder?.recording.duration
            if recorder?.isFull == true {
                Self.log.notice("gesture recording reached limit")
            }
        }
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
        logPalmBlock(step)
        logTimingIfDue(now: observation.time)
    }

    /// Сбросить счётчик сеанса.
    public func resetTallies() {
        tallies = [:]
    }

    /// Начать «Запись жестов для разбора» (только числа, без видео). Пишется, пока жесты включены.
    public func startRecording() {
        recorder = GestureRecorder(configuration: settings.configuration)
        recordedSeconds = 0
        Self.log.notice("gesture recording started")
    }

    /// Закончить запись; nil — запись не шла.
    public func stopRecording() -> GestureRecording? {
        defer {
            recorder = nil
            recordedSeconds = nil
        }
        if let recording = recorder?.recording {
            Self.log.notice("gesture recording stopped, \(recording.frames.count) frames")
        }
        return recorder?.recording
    }

    /// Сохранить запись в папку (вне репозитория) как gestures-ГГГГММДД-ЧЧММСС.json; возвращает путь.
    public nonisolated static func save(_ recording: GestureRecording, to folder: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("gestures-\(formatter.string(from: recording.created)).json")
        try recording.encoded().write(to: url, options: .atomic)
        return url
    }
}

// MARK: - Private

private extension GestureController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")

    func apply() {
        recognizer.configuration = settings.configuration
        if !settings.enabled {
            lastStep = nil
            if recorder != nil {
                Self.log.notice("gestures off during recording, frames kept")
            }
            recognizer = GestureRecognizer(configuration: settings.configuration)
        }
        onNeedsHandsChange?(needsHands)
    }

    /// Ладонь лежит, но не годится для предмета (тыльная сторона вверх, наклонена) дольше удержания — в журнал
    /// один раз за такой эпизод.
    func logPalmBlock(_ step: GestureStep) {
        guard let reason = step.palmBlock else {
            palmBlock = nil
            return
        }
        if palmBlock?.reason != reason {
            palmBlock = (reason, step.time, false)
        }
        guard var current = palmBlock, !current.logged, step.time - current.start >= settings.configuration.holdTime else {
            return
        }
        current.logged = true
        palmBlock = current
        Self.log.notice("rejected 🫴: \(reason.label, privacy: .public)")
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
