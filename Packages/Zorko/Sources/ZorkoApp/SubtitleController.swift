import Foundation
import Observation
import os
import ZorkoProcessing
import ZvonkoProcessing
import ZvonkoSpeech

/// Что с субтитрами.
public enum SubtitleState: Equatable, Sendable {
    case off
    /// Ждём ответа на запрос «Распознавание речи».
    case waitingPermission
    /// Качается модель распознавания: доля 0…1. Субтитров в кадре пока нет.
    case downloading(Double)
    /// Распознаватель готовится (проверка моделей, загрузка модели в память).
    case starting
    case running
    /// Не запустились: что не так и что сделать.
    case failed(String)
}

/// Что предложить рядом с ошибкой.
public enum SubtitleProblemAction: Equatable, Sendable {
    /// Открыть Системные настройки (разрешение).
    case settings
    /// Попробовать снова (загрузка модели не удалась).
    case retry
}

/// Счётчик сеанса для окна (Debug): фразы, средняя задержка, сколько раз язык выбран неверно.
public struct SubtitleStats: Equatable, Sendable {
    public var phrases = 0
    public var updates = 0
    /// Сумма задержек «конец слова → текст», с, и сколько их.
    public var latencySum: TimeInterval = 0
    public var latencyCount = 0
    /// Владелец отметил, что язык фразы выбран неверно.
    public var wrongLanguage = 0

    public var averageLatency: TimeInterval? { latencyCount == 0 ? nil : latencySum / Double(latencyCount) }

    public init() {}
}

/// Субтитры в кадре: настройки → распознаватель (`SpeechTranscribing`) → `SubtitleRenderer` в конвейере кадров.
/// Звук для распознавания отводится из звукового конвейера (`SpeechAudioTap`) — ровно то, что уходит
/// в Zvonko Microphone. Пока субтитры выключены, распознавание не работает и звук не отводится. Разрешение
/// «Распознавание речи» спрашивается, только когда субтитры включают. Перед запуском проверяются модели языков
/// (`SpeechModelProviding`): недостающие качаются, пока качаются — в кадре ничего, окно показывает прогресс.
@MainActor @Observable
public final class SubtitleController {
    public var settings: SubtitleSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.subtitles = settings
            renderer.style = settings.style
            if settings.enabled != oldValue.enabled || settings.language != oldValue.language {
                let language = settings.language.rawValue
                Self.log.notice("subtitles \(self.settings.enabled ? "on" : "off", privacy: .public), \(language, privacy: .public)")
                restart(userInitiated: true)
            }
        }
    }

    public private(set) var state = SubtitleState.off
    /// Что предложить рядом с ошибкой (`state == .failed`).
    public private(set) var problemAction = SubtitleProblemAction.settings
    /// Какие модели качаются сейчас.
    public private(set) var downloadingLanguages: [SpeechLanguage] = []
    /// Последнее распознанное (для отладки).
    public private(set) var lastUpdate: TranscriptUpdate?
    /// Последний промежуточный вариант (пустеет на финале) и последняя финальная фраза.
    public private(set) var lastPartial: TranscriptUpdate?
    public private(set) var lastFinal: TranscriptUpdate?
    /// Задержка последнего обновления, с.
    public private(set) var lastLatency: TimeInterval?
    public private(set) var stats = SubtitleStats()
    /// Идёт «Запись речи для разбора»: сколько секунд записано; nil — не идёт.
    public private(set) var recordedSeconds: Double?

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let renderer: SubtitleRenderer
    @ObservationIgnored private let pipeline: AudioPipeline
    @ObservationIgnored private let permission: SpeechPermission
    @ObservationIgnored private let models: any SpeechModelProviding
    @ObservationIgnored private let makeTranscriber: (SubtitleLanguage) -> any SpeechTranscribing
    /// Загрузка моделей: выключили или сменили язык — отменяется, переход не ждёт конца загрузки.
    @ObservationIgnored private var download: Task<Void, any Error>?
    @ObservationIgnored private var transcriber: (any SpeechTranscribing)?
    @ObservationIgnored private var reader: Task<Void, Never>?
    /// Номер запуска: включили и сразу выключили — устаревший запуск не подключается.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private let latency: SpeechLatencyMeter
    /// «Запись речи для разбора»: пишется и с очереди отвода, поэтому под замком.
    @ObservationIgnored private let recorderSlot = RecorderSlot()

    /// `models` — проверка и загрузка моделей, `makeTranscriber` — распознаватель для языка настройки
    /// (в тестах — фейки).
    public init(store: SettingsStore, renderer: SubtitleRenderer, pipeline: AudioPipeline, permission: SpeechPermission,
                models: any SpeechModelProviding, latency: SpeechLatencyMeter = SpeechLatencyMeter(),
                makeTranscriber: @escaping (SubtitleLanguage) -> any SpeechTranscribing) {
        self.store = store
        self.models = models
        self.latency = latency
        self.renderer = renderer
        self.pipeline = pipeline
        self.permission = permission
        self.makeTranscriber = makeTranscriber
        settings = store.subtitles
        renderer.style = settings.style
    }

    /// Микрофон в мьюте (ставит приложение): звук в распознавание не отводится (`AudioPipeline.isMuted`), надпись
    /// стирается, а то, что распознаватель ещё досылает, не рисуется. Анмьют — субтитры снова идут.
    public var microphoneMuted = false {
        didSet {
            guard microphoneMuted != oldValue else {
                return
            }
            Self.log.notice("subtitles \(self.microphoneMuted ? "muted" : "unmuted", privacy: .public)")
            if microphoneMuted {
                transcriber?.finishPhrase()
                renderer.clear()
                lastPartial = nil
            }
            renderer.isListening = !microphoneMuted && transcriber != nil
        }
    }

    /// Запуск приложения: субтитры были включены — запускаются, но разрешение заново не спрашивается.
    public func start() {
        if settings.enabled {
            restart(userInitiated: false)
        }
    }

    public func shutdown() {
        generation += 1
        download?.cancel()
        let previous = transition
        transition = Task { [weak self] in
            await previous?.value
            await self?.stopRunning()
        }
    }

    /// Дождаться, пока включение или выключение закончится (для тестов).
    func waitForTransition() async {
        while let current = transition {
            await current.value
            if transition == current {
                return
            }
        }
    }

    /// Строка для панели.
    public var statusText: String {
        switch state {
        case .off: "выкл"
        case .waitingPermission: "ждём разрешения"
        case let .downloading(fraction): "качается модель \(Self.percent(fraction))"
        case .starting: "запускаются…"
        case .running: microphoneMuted ? "молчат, микрофон выключен" : "вкл"
        case .failed: "не работают"
        }
    }

    /// Что сделать, если не запустились; nil — всё в порядке.
    public var problem: String? {
        if case let .failed(message) = state {
            return message
        }
        return nil
    }

    /// Почему субтитров пока нет, пока качается модель; nil — не качается.
    public var downloadText: String? {
        guard case let .downloading(fraction) = state else {
            return nil
        }
        let names = downloadingLanguages.map(Self.name).joined(separator: " и ")
        return "Скачивается модель распознавания (\(names)): \(Self.percent(fraction)). Субтитры появятся в кадре, "
            + "когда загрузка закончится. Скачивается только модель, распознавание — на этом Mac"
    }

    public var permissionStatusText: String { permission.statusText }

    /// Попробовать снова после ошибки (например, загрузки модели).
    public func retry() {
        if settings.enabled {
            restart(userInitiated: true)
        }
    }

    /// Открыть Системные настройки, если разрешение не дали.
    public func requestPermission() {
        Task { _ = await permission.request() }
    }

    /// Отметить, что язык последней фразы выбран неверно (Debug, для счётчика и журнала).
    public func markWrongLanguage() {
        stats.wrongLanguage += 1
        let language = lastFinal?.language.rawValue ?? "-"
        Self.log.notice("wrong language marked, chosen \(language, privacy: .public)")
    }

    public func resetStats() {
        stats = SubtitleStats()
    }

    /// Начать «Запись речи для разбора»: обработанный звук 16 кГц и всё, что выдаёт распознаватель.
    public func startRecording() {
        recorderSlot.recorder = SpeechRecorder(languageSetting: settings.language.rawValue)
        recordedSeconds = 0
        Self.log.notice("speech recording started")
    }

    /// «Буквы изо рта» для отладки: рот, буквы в полёте, слова и время рендера.
    public var letterStats: SubtitleLetterStats { renderer.letterStats }

    /// Закончить запись; nil — запись не шла.
    public func stopRecording() -> SpeechRecorder? {
        let recorder = recorderSlot.recorder
        recorderSlot.recorder = nil
        recordedSeconds = nil
        if let recorder {
            Self.log.notice("speech recording stopped, \(recorder.duration, privacy: .public) s")
        }
        return recorder
    }

    /// Настоящий распознаватель для языка настройки: два (ru и en) при автоопределении.
    public nonisolated static func liveTranscriber(_ language: SubtitleLanguage) -> any SpeechTranscribing {
        switch language {
        case .auto: SpeechTranscribers.bilingual()
        case .russian: SpeechTranscribers.single(.russian)
        case .english: SpeechTranscribers.single(.english)
        }
    }

    /// Понятный текст ошибки распознавателя.
    public nonisolated static func message(_ error: SpeechTranscriberError) -> String {
        switch error {
        case .notAuthorized:
            return "Нет разрешения «Распознавание речи». Включите его в Системных настройках → Конфиденциальность"
        case let .unsupported(language):
            return "Распознавание \(title(language)) на этом Mac не поддерживается"
        case let .modelMissing(language):
            return "Модель для распознавания \(title(language)) ещё не скачана. Нажмите «Повторить», чтобы скачать её"
        case let .failed(reason):
            return "Распознавание не запустилось: \(reason)"
        }
    }

    /// Понятный текст ошибки загрузки модели.
    public nonisolated static func message(_ error: SpeechModelError) -> String {
        switch error {
        case let .unsupported(language):
            "Распознавание \(title(language)) на этом Mac не поддерживается"
        case .offline:
            "Модель распознавания не скачалась: нет сети. Подключитесь к интернету и нажмите «Повторить»"
        case .noSpace:
            "Модель распознавания не скачалась: мало места на диске. Освободите место и нажмите «Повторить»"
        case let .failed(reason):
            "Модель распознавания не скачалась: \(reason). Нажмите «Повторить»"
        }
    }

    /// Какие модели нужны для языка настройки.
    public nonisolated static func languages(_ language: SubtitleLanguage) -> [SpeechLanguage] {
        switch language {
        case .auto: [.russian, .english]
        case .russian: [.russian]
        case .english: [.english]
        }
    }
}

// MARK: - Private

private extension SubtitleController {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "subtitles")

    nonisolated static func title(_ language: SpeechLanguage) -> String {
        language == .russian ? "русского" : "английского"
    }

    nonisolated static func name(_ language: SpeechLanguage) -> String {
        language == .russian ? "русский" : "английский"
    }

    nonisolated static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    /// Остановить текущее и, если субтитры включены, запустить заново. Переходы идут по очереди.
    func restart(userInitiated: Bool) {
        generation += 1
        download?.cancel()
        let current = generation
        let previous = transition
        transition = Task { [weak self] in
            await previous?.value
            await self?.stopRunning()
            await self?.run(generation: current, userInitiated: userInitiated)
        }
    }

    func run(generation current: Int, userInitiated: Bool) async {
        guard settings.enabled, current == generation else {
            return
        }
        state = .waitingPermission
        permission.refresh()
        let granted = userInitiated ? await permission.request() : permission.isGranted
        guard current == generation else {
            return
        }
        guard granted else {
            fail(Self.message(.notAuthorized), action: .settings)
            return
        }
        state = .starting
        guard await prepareModels(generation: current) else {
            return
        }
        state = .starting
        let transcriber = makeTranscriber(settings.language)
        let stream: AsyncStream<TranscriptUpdate>
        do {
            stream = try await transcriber.start()
        } catch {
            let speechError = error as? SpeechTranscriberError ?? .failed(error.localizedDescription)
            fail(Self.message(speechError), action: speechError == .notAuthorized ? .settings : .retry)
            return
        }
        guard current == generation, settings.enabled else {
            await transcriber.stop()
            return
        }
        self.transcriber = transcriber
        latency.reset()
        pipeline.speechTap = SpeechAudioTap { [latency, recorderSlot] event in
            switch event {
            case let .samples(samples):
                transcriber.append(samples)
                latency.noteAudio(count: samples.count)
                recorderSlot.recorder?.append(samples)
            case .restart:
                transcriber.finishPhrase()
            }
        }
        reader = Task { [weak self, renderer] in
            for await update in stream {
                // Мьют: досланное распознавателем не рисуется и не считается.
                guard self?.microphoneMuted != true else {
                    continue
                }
                renderer.apply(text: update.text, isFinal: update.isFinal)
                self?.received(update)
            }
        }
        renderer.isListening = !microphoneMuted
        state = .running
    }

    /// Модели языков на месте: недостающие качаются. false — не вышло или запуск устарел.
    func prepareModels(generation current: Int) async -> Bool {
        let languages = Self.languages(settings.language)
        do {
            let missing = try await models.missing(languages)
            guard current == generation else {
                return false
            }
            guard !missing.isEmpty else {
                return true
            }
            let names = missing.map(\.rawValue).joined(separator: ",")
            Self.log.notice("downloading speech models \(names, privacy: .public)")
            downloadingLanguages = missing
            state = .downloading(0)
            let stream = models.download(missing)
            let task = Task { [weak self] in
                for try await fraction in stream {
                    guard let self, current == generation else {
                        return
                    }
                    state = .downloading(fraction)
                }
            }
            download = task
            defer {
                downloadingLanguages = []
                if download == task {
                    download = nil
                }
            }
            try await task.value
            guard current == generation else {
                return false
            }
            Self.log.notice("speech models ready")
            return true
        } catch {
            guard current == generation else {
                return false
            }
            fail(Self.message(SpeechModels.reason(error)), action: .retry)
            return false
        }
    }

    func fail(_ message: String, action: SubtitleProblemAction) {
        Self.log.error("subtitles failed: \(message, privacy: .public)")
        problemAction = action
        state = .failed(message)
    }

    func stopRunning() async {
        pipeline.speechTap = nil
        let transcriber = self.transcriber
        self.transcriber = nil
        await transcriber?.stop()
        await reader?.value
        reader = nil
        renderer.isListening = false
        renderer.clear()
        lastUpdate = nil
        lastPartial = nil
        state = .off
    }

    func received(_ update: TranscriptUpdate) {
        let delay = latency.latency(of: update)
        lastUpdate = update
        lastLatency = delay
        stats.updates += 1
        if let delay {
            stats.latencySum += delay
            stats.latencyCount += 1
        }
        if let recorder = recorderSlot.recorder {
            recorder.append(update, latency: delay)
            recordedSeconds = recorder.duration
        }
        guard update.isFinal else {
            lastPartial = update
            return
        }
        lastPartial = nil
        lastFinal = update
        stats.phrases += 1
        let language = update.language.rawValue
        let milliseconds = Int((delay ?? -0.001) * 1000)
        Self.log.notice("phrase \(language, privacy: .public), \(milliseconds, privacy: .public) ms: \(update.text, privacy: .private)")
    }
}

/// Запись речи, доступная и с очереди отвода звука.
private final class RecorderSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SpeechRecorder?

    var recorder: SpeechRecorder? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
