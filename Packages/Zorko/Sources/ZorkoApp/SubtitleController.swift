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
    /// Распознаватель готовится (модель загружается).
    case starting
    case running
    /// Не запустились: что не так и что сделать.
    case failed(String)
}

/// Субтитры в кадре: настройки → распознаватель (`SpeechTranscribing`) → `SubtitleRenderer` в конвейере кадров.
/// Звук для распознавания отводится из звукового конвейера (`SpeechAudioTap`) — ровно то, что уходит
/// в Zvonko Microphone. Пока субтитры выключены, распознавание не работает и звук не отводится. Разрешение
/// «Распознавание речи» спрашивается, только когда субтитры включают.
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
    /// Последнее распознанное (для отладки): промежуточный и финальный текст.
    public private(set) var lastUpdate: TranscriptUpdate?

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let renderer: SubtitleRenderer
    @ObservationIgnored private let pipeline: AudioPipeline
    @ObservationIgnored private let permission: SpeechPermission
    @ObservationIgnored private let makeTranscriber: (SubtitleLanguage) -> any SpeechTranscribing
    @ObservationIgnored private var transcriber: (any SpeechTranscribing)?
    @ObservationIgnored private var reader: Task<Void, Never>?
    /// Номер запуска: включили и сразу выключили — устаревший запуск не подключается.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var transition: Task<Void, Never>?

    /// `makeTranscriber` — распознаватель для языка настройки (в тестах — фейк).
    public init(store: SettingsStore, renderer: SubtitleRenderer, pipeline: AudioPipeline, permission: SpeechPermission,
                makeTranscriber: @escaping (SubtitleLanguage) -> any SpeechTranscribing) {
        self.store = store
        self.renderer = renderer
        self.pipeline = pipeline
        self.permission = permission
        self.makeTranscriber = makeTranscriber
        settings = store.subtitles
        renderer.style = settings.style
    }

    /// Запуск приложения: субтитры были включены — запускаются, но разрешение заново не спрашивается.
    public func start() {
        if settings.enabled {
            restart(userInitiated: false)
        }
    }

    public func shutdown() {
        generation += 1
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
        case .starting: "запускаются…"
        case .running: "вкл"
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

    public var permissionStatusText: String { permission.statusText }

    /// Открыть Системные настройки, если разрешение не дали.
    public func requestPermission() {
        Task { _ = await permission.request() }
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
            return "Нет модели для распознавания \(title(language)) на устройстве. Скачайте её: Системные настройки → "
                + "Клавиатура → Диктовка, язык «\(title(language))»"
        case let .failed(reason):
            return "Распознавание не запустилось: \(reason)"
        }
    }
}

// MARK: - Private

private extension SubtitleController {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "subtitles")

    nonisolated static func title(_ language: SpeechLanguage) -> String {
        language == .russian ? "русского" : "английского"
    }

    /// Остановить текущее и, если субтитры включены, запустить заново. Переходы идут по очереди.
    func restart(userInitiated: Bool) {
        generation += 1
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
            state = .failed(Self.message(.notAuthorized))
            return
        }
        state = .starting
        let transcriber = makeTranscriber(settings.language)
        let stream: AsyncStream<TranscriptUpdate>
        do {
            stream = try await transcriber.start()
        } catch {
            let speechError = error as? SpeechTranscriberError ?? .failed(error.localizedDescription)
            Self.log.error("subtitles failed: \(Self.message(speechError), privacy: .public)")
            state = .failed(Self.message(speechError))
            return
        }
        guard current == generation, settings.enabled else {
            await transcriber.stop()
            return
        }
        self.transcriber = transcriber
        pipeline.speechTap = SpeechAudioTap { event in
            switch event {
            case let .samples(samples):
                transcriber.append(samples)
            case .restart:
                transcriber.finishPhrase()
            }
        }
        reader = Task { [weak self, renderer] in
            for await update in stream {
                renderer.apply(text: update.text, isFinal: update.isFinal)
                self?.received(update)
            }
        }
        state = .running
    }

    func stopRunning() async {
        pipeline.speechTap = nil
        let transcriber = self.transcriber
        self.transcriber = nil
        await transcriber?.stop()
        await reader?.value
        reader = nil
        renderer.clear()
        lastUpdate = nil
        state = .off
    }

    func received(_ update: TranscriptUpdate) {
        lastUpdate = update
        if update.isFinal {
            let language = update.language.rawValue
            Self.log.notice("phrase \(language, privacy: .public): \(update.text, privacy: .private)")
        }
    }
}
