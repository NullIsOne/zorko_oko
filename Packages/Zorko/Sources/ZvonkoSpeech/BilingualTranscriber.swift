import Foundation

/// Автоопределение ru/en: два распознавателя (русский и английский) слушают один и тот же звук, наружу идёт
/// один поток — язык каждой фразы выбирает `LanguageChooser`. Часы проверяются на каждом куске звука
/// (`append`), поэтому своих таймеров нет: без звука ничего и не происходит.
public final class BilingualTranscriber: SpeechTranscribing, @unchecked Sendable {
    private let transcribers: [SpeechLanguage: any SpeechTranscribing]
    private let clock: @Sendable () -> TimeInterval
    private let lock = NSLock()
    // Под `lock`.
    private var chooser: LanguageChooser
    private var output: AsyncStream<TranscriptUpdate>.Continuation?
    private var readers: [Task<Void, Never>] = []

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    public init(russian: any SpeechTranscribing, english: any SpeechTranscribing, initial: SpeechLanguage = .russian,
                clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        transcribers = [.russian: russian, .english: english]
        chooser = LanguageChooser(initial: initial)
        self.clock = clock
    }

    /// Язык последней фразы.
    public var currentLanguage: SpeechLanguage { lock.withLock { chooser.current } }

    /// Фраза закончена, язык ещё выбирается.
    public var isDeciding: Bool { lock.withLock { chooser.isDeciding } }

    public func start() async throws -> AsyncStream<TranscriptUpdate> {
        var streams: [SpeechLanguage: AsyncStream<TranscriptUpdate>] = [:]
        do {
            for language in SpeechLanguage.allCases {
                streams[language] = try await transcribers[language]?.start()
            }
        } catch {
            for transcriber in transcribers.values {
                await transcriber.stop()
            }
            throw error
        }
        let (stream, continuation) = AsyncStream.makeStream(of: TranscriptUpdate.self)
        let readers = streams.values.map { source in
            Task { [weak self] in
                for await update in source {
                    self?.receive(update)
                }
            }
        }
        lock.withLock {
            chooser.resetAudioTime()
            output = continuation
            self.readers = readers
        }
        return stream
    }

    public func append(_ samples: [Float]) {
        for transcriber in transcribers.values {
            transcriber.append(samples)
        }
        let now = clock()
        lock.withLock { emitLocked(chooser.tick(now: now)) }
    }

    public func finishPhrase() {
        for transcriber in transcribers.values {
            transcriber.finishPhrase()
        }
    }

    public func stop() async {
        for transcriber in transcribers.values {
            await transcriber.stop()
        }
        // Последние обновления распознавателей дочитываются и решаются до закрытия потока: не пропадают.
        let readers = lock.withLock {
            defer { self.readers = [] }
            return self.readers
        }
        for reader in readers {
            await reader.value
        }
        lock.withLock {
            emitLocked(chooser.flush())
            output?.finish()
            output = nil
        }
    }
}

// MARK: - Private

private extension BilingualTranscriber {
    func receive(_ update: TranscriptUpdate) {
        let now = clock()
        lock.withLock { emitLocked(chooser.receive(update, now: now)) }
    }

    /// Под `lock`: порядок обновлений тот же, в каком их выдал выбор языка (`yield` не блокирует).
    func emitLocked(_ updates: [TranscriptUpdate]) {
        for update in updates {
            output?.yield(update)
        }
    }
}
