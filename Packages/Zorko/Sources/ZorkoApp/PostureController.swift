import Foundation
import Observation
import os
import ZorkoVision

/// Почему уведомления нет, хотя поза плохая (значок при этом меняется всё равно).
public enum PostureReminderSkip: String, Sendable {
    case permission = "нет разрешения"
    case call = "звонок"
    case interval = "интервал"
}

/// «Запомнить, как сижу ровно».
public enum PostureCapture: Equatable, Sendable {
    case idle
    /// Копим положения до этого времени (часы контроллера).
    case collecting(until: TimeInterval)
    /// Лица (на Kinect — или глубины) за это время не было.
    case failed
}

/// Осанка: рамка лица из анализатора → положение головы → `PostureEvaluator` → значок и уведомление.
/// Пока выключено, анализатор ради осанки не работает. Уведомление — не чаще выбранного интервала, не во время
/// звонка и только с разрешением; значок меняется всегда.
///
/// Время — по часам анализатора (`systemUptime`), в тестах подставное.
@MainActor @Observable
public final class PostureController {
    /// Сколько собирать положения для эталона, с.
    public static let captureTime: TimeInterval = 3
    /// Меньше образцов эталон не дают.
    public static let captureMinimumSamples = 3
    /// После смены камеры кадры прежней ещё могут дойти: столько не слушаем, с.
    public static let settleTime: TimeInterval = 1
    /// Кадров нет дольше — считаем, что лица не видно, с.
    public static let silenceAfter: TimeInterval = 1.5
    /// История для отладочного графика, с.
    public static let historyTime: TimeInterval = 120
    /// «Напомнить сейчас»: сколько держать значок, с.
    public static let previewTime: TimeInterval = 10

    public var settings: PostureSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.posture = settings
            evaluator.sensitivity = settings.sensitivity
            if settings.enabled != oldValue.enabled {
                enabledChanged()
            }
        }
    }

    /// Последняя оценка; nil — выключено или источник только что сменился.
    public private(set) var reading: PostureReading?
    /// Поза плохая: значок в строке меню другой.
    public private(set) var isAlerting = false
    public private(set) var capture = PostureCapture.idle
    /// Эталон Kinect сброшен: мотор сменил наклон.
    public private(set) var tiltDroppedReference = false
    /// Почему последнего напоминания не было; nil — было или не нужно.
    public private(set) var lastSkip: PostureReminderSkip?
    /// Оценки за последние `historyTime` секунд (отладка).
    public private(set) var history: [PostureReading] = []
    /// Идёт «Запись позы для разбора»: сколько секунд записано; nil — не идёт.
    public private(set) var recordedSeconds: TimeInterval?
    /// Как человек сидит сейчас — разметка записи.
    public var recordingLabel = PostureRecording.Label.straight

    /// Читает ли звонок камеру; nil — определить нельзя (мост OBS).
    @ObservationIgnored public var cameraInUse: Bool?
    /// Слушает ли звонок Zvonko Microphone; nil — неизвестно.
    @ObservationIgnored public var microphoneListened: Bool?
    /// Осанку включили или выключили (Kinect нужна глубина).
    @ObservationIgnored public var onEnabledChange: ((Bool) -> Void)?

    public let permission: NotificationPermission

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let analyzer: FaceLandmarksAnalyzer?
    @ObservationIgnored private let notifier: any PostureNotifying
    @ObservationIgnored private let clock: () -> TimeInterval
    @ObservationIgnored private var evaluator: PostureEvaluator
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var source: PostureSource?
    @ObservationIgnored private var sourceChangedAt: TimeInterval = -.infinity
    @ObservationIgnored private var lastObservedAt: TimeInterval = -.infinity
    @ObservationIgnored private var lastReminderAt: TimeInterval?
    /// За эту сутулость уже напоминали: ждём следующего раза, это не пропуск.
    @ObservationIgnored private var remindedThisTime = false
    @ObservationIgnored private var captured: [PosturePosition] = []
    @ObservationIgnored private var recording: PostureRecording?
    @ObservationIgnored private var recordingSource: PostureSource?
    /// До какого времени держать значок после «Напомнить сейчас».
    @ObservationIgnored private var previewUntil: TimeInterval?

    /// `analyzer` — nil в тестах (образцы подаются через `observe`).
    public init(store: SettingsStore, analyzer: FaceLandmarksAnalyzer?, permission: NotificationPermission,
                notifier: any PostureNotifying, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.store = store
        self.analyzer = analyzer
        self.permission = permission
        self.notifier = notifier
        self.clock = clock
        settings = store.posture
        evaluator = PostureEvaluator(sensitivity: store.posture.sensitivity)
    }

    /// Идёт звонок: камеру или Zvonko Microphone кто-то читает. Через мост OBS камера этого не говорит — тогда
    /// решает микрофон.
    public var isInCall: Bool { cameraInUse == true || microphoneListened == true }

    /// Эталон для текущей камеры.
    public var reference: PostureReference? { source.flatMap { settings[$0] } }

    /// Запуск приложения: осанка была включена — работает дальше, разрешение заново не спрашивается.
    public func start() {
        started = true
        guard settings.enabled else {
            return
        }
        Task { await permission.refresh() }
        listen()
    }

    public func shutdown() {
        started = false
        listen()
    }

    /// Какая камера сейчас даёт кадры.
    public func sourceChanged(to source: PostureSource) {
        guard source != self.source else {
            return
        }
        self.source = source
        sourceChangedAt = clock()
        tiltDroppedReference = false
        restart()
        listen()
    }

    /// Мотор Kinect наклонил камеру: высота головы в кадре теперь другая, эталон не годится.
    public func kinectTiltChanged() {
        guard settings[.kinect] != nil else {
            return
        }
        Self.log.notice("kinect tilt changed, reference dropped")
        settings[.kinect] = nil
        if source == .kinect {
            tiltDroppedReference = true
            capture = .idle
        }
    }

    /// «Запомнить, как сижу ровно»: медиана положений за `captureTime`.
    public func remember() {
        guard settings.enabled else {
            return
        }
        captured = []
        capture = .collecting(until: clock() + Self.captureTime)
    }

    /// Образец позы (уже на главном потоке); nil — лица или глубины на кадре нет.
    public func observe(_ sample: PostureSample?, time: TimeInterval) {
        guard settings.enabled, let source, time >= sourceChangedAt + Self.settleTime else {
            return
        }
        guard sample == nil || sample?.source == source else {
            return
        }
        lastObservedAt = time
        if case .collecting = capture, let sample {
            captured.append(sample.position)
        }
        finishCaptureIfDue(now: time)
        let new = evaluator.update(sample, reference: reference, time: time)
        handle(new)
        record(sample, state: new.state, time: time)
    }

    /// «Напомнить сейчас» (отладка): уведомление и значок без сутулости и без проверок интервала и звонка.
    public func remindNow() {
        Self.log.notice("reminder sent by hand")
        previewUntil = clock() + Self.previewTime
        setAlerting(true)
        notifier.remind()
    }

    /// Начать «Запись позы для разбора». Без эталона разбирать нечего — false.
    @discardableResult
    public func startRecording() -> Bool {
        guard settings.enabled, let reference else {
            return false
        }
        recording = PostureRecording(sensitivity: settings.sensitivity, reference: reference)
        recordingSource = source
        recordingLabel = .straight
        recordedSeconds = 0
        Self.log.notice("posture recording started")
        return true
    }

    /// Закончить запись; nil — запись не шла.
    public func stopRecording() -> PostureRecording? {
        defer {
            recording = nil
            recordedSeconds = nil
        }
        if let recording {
            Self.log.notice("posture recording stopped, \(recording.duration, privacy: .public) s")
        }
        return recording
    }

    /// Сохранить запись в папку (вне репозитория) как posture-ГГГГММДД-ЧЧММСС.json; возвращает путь.
    public nonisolated static func save(_ recording: PostureRecording, to folder: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("posture-\(formatter.string(from: recording.created)).json")
        try recording.encoded().write(to: url, options: .atomic)
        return url
    }

    /// Раз в секунду: кадров нет — лица не видно; звонок кончился или прошёл интервал — пора напомнить.
    public func tick() {
        guard settings.enabled else {
            return
        }
        let now = clock()
        finishCaptureIfDue(now: now)
        if now - lastObservedAt > Self.silenceAfter {
            handle(evaluator.update(nil, reference: reference, time: now))
        } else {
            remindIfNeeded(now: now)
        }
    }
}

// MARK: - Private

private extension PostureController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "posture")

    func enabledChanged() {
        Self.log.notice("posture \(self.settings.enabled ? "on" : "off", privacy: .public)")
        restart()
        listen()
        onEnabledChange?(settings.enabled)
        if settings.enabled {
            Task { await permission.request() }
        }
    }

    /// Подписка на анализатор и таймер — только пока осанка включена.
    func listen() {
        guard started, settings.enabled, let source else {
            analyzer?.onObservation = nil
            timer?.invalidate()
            timer = nil
            return
        }
        analyzer?.onObservation = { [weak self] face in
            let position = face.box.flatMap {
                PosturePosition.measure(face: $0, frameSize: face.frameSize, depth: face.depth, source: source)
            }
            let sample = position.map { PostureSample(time: face.time, source: source, position: $0) }
            Task { @MainActor in
                self?.observe(sample, time: face.time)
            }
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    /// Всё, что известно о позе, — сначала (другая камера, включили или выключили).
    func restart() {
        evaluator.reset()
        reading = nil
        capture = .idle
        captured = []
        lastSkip = nil
        remindedThisTime = false
        history = []
        previewUntil = nil
        setAlerting(false)
    }

    func finishCaptureIfDue(now: TimeInterval) {
        guard case let .collecting(until) = capture, now >= until, let source else {
            return
        }
        guard captured.count >= Self.captureMinimumSamples, let position = PosturePosition.median(captured) else {
            Self.log.notice("reference not captured: \(self.captured.count) samples")
            capture = .failed
            return
        }
        capture = .idle
        tiltDroppedReference = false
        settings[source] = PostureReference(position: position)
        Self.log.notice("reference for \(source.key, privacy: .private(mask: .hash)): \(String(describing: position), privacy: .public)")
    }

    func handle(_ new: PostureReading) {
        let old = reading?.state
        reading = new
        history.append(new)
        history.removeAll { new.time - $0.time > Self.historyTime }
        if let until = previewUntil, new.time >= until {
            previewUntil = nil
        }
        if new.state != old {
            Self.log.notice("posture \(old?.rawValue ?? "-", privacy: .public) → \(new.state.rawValue, privacy: .public)")
            lastSkip = nil
            remindedThisTime = false
            if new.state == .bad {
                // Разрешение могли дать или забрать в Системных настройках.
                Task { await permission.refresh() }
            }
            if new.state == .good {
                notifier.withdraw()
            }
        }
        setAlerting(new.state == .bad || previewUntil != nil)
        remindIfNeeded(now: new.time)
    }

    /// В записи — только камера, с которой её начали: эталон у неё один.
    func record(_ sample: PostureSample?, state: PostureState, time: TimeInterval) {
        guard recording != nil, source == recordingSource else {
            return
        }
        recording?.append(.init(time: time, position: sample?.position, label: recordingLabel, state: state))
        recordedSeconds = recording?.duration
    }

    func setAlerting(_ alerting: Bool) {
        if alerting != isAlerting {
            isAlerting = alerting
        }
    }

    /// Напомнить, если поза плохая и ничего не мешает. Причина отказа пишется в журнал один раз, пока не сменится.
    func remindIfNeeded(now: TimeInterval) {
        guard reading?.state == .bad else {
            return
        }
        if let skip = reasonToSkip(now: now) {
            if skip != lastSkip, !(skip == .interval && remindedThisTime) {
                lastSkip = skip
                Self.log.notice("reminder skipped: \(skip.rawValue, privacy: .public)")
            }
            return
        }
        lastSkip = nil
        remindedThisTime = true
        lastReminderAt = now
        Self.log.notice("reminder sent")
        notifier.remind()
    }

    func reasonToSkip(now: TimeInterval) -> PostureReminderSkip? {
        if !permission.isGranted {
            return .permission
        }
        if isInCall {
            return .call
        }
        if let lastReminderAt, now - lastReminderAt < Double(settings.reminderMinutes) * 60 {
            return .interval
        }
        return nil
    }
}
