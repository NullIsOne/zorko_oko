import Foundation
import Testing
import ZvonkoTestSupport
@testable import ZvonkoSpeech

/// Отладка субтитров: WER, задержка, «Запись речи для разбора» и её разбор — на синтетике.
@Suite(.timeLimit(.minutes(1))) struct SpeechDebugTests {
    @Test func wordErrorRate() {
        #expect(WordErrorRate.compute(reference: "Привет, как дела?", hypothesis: "привет как дела") == .init(errors: 0, words: 3))
        // Замена, пропуск и вставка.
        #expect(WordErrorRate.compute(reference: "раз два три четыре", hypothesis: "раз два три") == .init(errors: 1, words: 4))
        #expect(WordErrorRate.compute(reference: "one two", hypothesis: "one two three") == .init(errors: 1, words: 2))
        // «ё» и «е», регистр и апостроф — не ошибка.
        #expect(WordErrorRate.compute(reference: "Ещё раз, don't", hypothesis: "еще РАЗ don't").errors == 0)
        #expect(abs(WordErrorRate(errors: 1, words: 4).rate - 0.25) < 1e-9)
    }

    /// Задержка: конец слова на 1,0 с звука подан в момент 11,0; текст пришёл в 11,4 — 400 мс.
    @Test func latencyFromAudioPosition() {
        let clock = SpeechTestClock()
        clock.now = 10
        let meter = SpeechLatencyMeter { clock.now }
        for _ in 0 ..< 20 {
            clock.now += 0.1
            meter.noteAudio(count: 1600)
        }
        clock.now = 11.4
        let update = FakeSpeechTranscriber.update("раз два три", language: .russian, isFinal: true, start: 0.1)
        // Слова 0,1–1,0 с: конец 1,0 с звука подан на 10-м куске, в 11,0.
        let latency = meter.latency(of: update)
        #expect(latency.map { abs($0 - 0.4) < 1e-6 } == true)
        // Звук, которого ещё не подали, — без задержки.
        #expect(meter.latency(of: FakeSpeechTranscriber.update("далеко", language: .russian, isFinal: true, start: 5)) == nil)
        meter.reset()
        #expect(meter.latency(of: update) == nil)
    }

    /// Запись: звук в WAV 16 кГц и распознавание в JSON; читается обратно и разбирается.
    @Test func recordingRoundTrip() throws {
        let clock = SpeechTestClock()
        let recorder = SpeechRecorder(languageSetting: "auto", created: Date(timeIntervalSince1970: 0)) { clock.now }
        recorder.append([Float](repeating: 0.25, count: 16000))
        clock.now = 0.5
        recorder.append(FakeSpeechTranscriber.update("привет", language: .russian, isFinal: false), latency: 0.3)
        clock.now = 1
        recorder.append(FakeSpeechTranscriber.update("привет мир", language: .russian, isFinal: true), latency: 0.5)
        recorder.append(FakeSpeechTranscriber.update("hello", language: .english, isFinal: true), latency: 0.7)
        #expect(abs(recorder.duration - 1) < 1e-9)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-speech-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try recorder.save(to: folder)
        // Имя папки — по местному времени создания.
        #expect(saved.lastPathComponent.hasPrefix("speech-1970"))
        let wav = try Data(contentsOf: saved.appendingPathComponent(SpeechRecording.audioFile))
        #expect(wav.count == 44 + 16000 * 2)
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        let decoded = try SpeechRecording.decode(Data(contentsOf: saved.appendingPathComponent(SpeechRecording.transcriptFile)))
        #expect(decoded == recorder.snapshot.recording)
        #expect(decoded.entries.map(\.time) == [0.5, 1, 1])
        #expect(decoded.finals.map(\.text) == ["привет мир", "hello"])

        let replay = SpeechReplay.run(decoded, reference: "# язык: ru\nПривет, мир!")
        #expect(replay.phrases == 2)
        #expect(replay.languages == [.russian: 1, .english: 1])
        #expect(replay.wer == WordErrorRate(errors: 1, words: 2))
        #expect(replay.languageAccuracy == 0.5)
        #expect(replay.latencySummary?.median == 0.5)
        let text = replay.text(title: "синтетика")
        #expect(text.contains("WER: 50.0 %"))
        #expect(text.contains("Язык фразы выбран верно: 50 % (1 из 2)"))
        #expect(!text.contains("привет"))
    }

    /// Выравнивание: замена, пропуск и вставка; ошибки делятся по языку сказанного слова.
    @Test func wordAlignment() {
        let alignment = WordAlignment(reference: ["мы", "используем", "apple", "speech"],
                                      hypothesis: ["мы", "используем", "эпл", "speech", "так"])
        #expect(alignment.errors == 2)
        #expect(alignment.referenceIndex == [0, 1, 2, 3, nil])
        let byLanguage = alignment.errors(by: WordAlignment.language(of:))
        #expect(byLanguage[.russian] == WordErrorRate(errors: 0, words: 2))
        // «эпл» вместо «apple» и лишнее «так» после «speech» — обе ошибки на английских словах.
        #expect(byLanguage[.english] == WordErrorRate(errors: 2, words: 2))
        #expect(WordAlignment(reference: ["раз", "два"], hypothesis: ["раз"]).steps.last == .deletion(reference: 1))
        #expect(WordAlignment.language(of: "привет") == .russian)
        #expect(WordAlignment.language(of: "don't") == .english)
        #expect(WordAlignment.language(of: "142") == nil)
    }

    /// Разбор смешанной речи: язык фразы — по сопоставленным сказанным словам; повтор уже показанного звука,
    /// хвост без финала, фразы из одной пунктуации и места медленных промежуточных.
    @Test func mixedReplay() {
        func entry(_ time: Double, _ latency: Double?, _ update: TranscriptUpdate) -> SpeechRecording.Entry {
            SpeechRecording.Entry(time: time, latency: latency, update: update)
        }
        let recording = SpeechRecording(created: Date(timeIntervalSince1970: 0), languageSetting: "auto", entries: [
            entry(0.5, 0.3, FakeSpeechTranscriber.update("привет", language: .russian, isFinal: false)),
            entry(0.8, 0.1, FakeSpeechTranscriber.update("привет всем", language: .russian, isFinal: false)),
            entry(1.5, 1.2, FakeSpeechTranscriber.update("привет всем", language: .russian, isFinal: true)),
            // Английская фраза, но выбран русский; начало повторяет уже показанное «всем».
            entry(2.0, 0.2, FakeSpeechTranscriber.update("hello", language: .english, isFinal: false)),
            entry(3.0, 2.0, FakeSpeechTranscriber.update("всем hello there", language: .russian, isFinal: true,
                                                         start: 0.3)),
            entry(3.1, 1.0, FakeSpeechTranscriber.update(".", language: .english, isFinal: true, start: 2)),
            entry(3.5, 0.1, FakeSpeechTranscriber.update("до завтра", language: .russian, isFinal: false))
        ])
        let replay = SpeechReplay.run(recording, reference: "Привет всем. Hello there! До завтра.")
        #expect(replay.phrases == 2)
        #expect(replay.languages == [.russian: 2])
        #expect(replay.wer == WordErrorRate(errors: 1, words: 6))
        // Лишнее «всем» встаёт после «привет» — ошибка на русских словах.
        #expect(replay.werByLanguage[.russian] == WordErrorRate(errors: 1, words: 4))
        #expect(replay.werByLanguage[.english] == WordErrorRate(errors: 0, words: 2))
        #expect(replay.judgedPhrases == 2)
        #expect(replay.correctPhrases == 1)
        #expect(replay.repeatedWords == 1)
        #expect(replay.tailWords == 2)
        #expect(replay.partialLatencies == [0.3, 0.1, 0.2, 0.1])
        #expect(replay.finalLatencies == [1.2, 2.0, 1.0])
        #expect(SpeechReplay.summary(replay.finalLatencies)?.max == 2.0)
        #expect(replay.slowPlaces == [.start: 1])
        #expect(replay.maxByPlace == [.start: 0.3, .middle: 0.1, .languageSwitch: 0.2])
        let text = replay.text(title: "смесь")
        #expect(text.contains("Язык фразы выбран верно: 50 % (1 из 2)"))
        #expect(!text.contains("hello"))
    }
}

/// Прогон по записям владельца («Запись речи для разбора»): только если путь к ним задан
/// (`TEST_RUNNER_ZORKO_SPEECH_RECORDINGS=/путь/speech-…:/путь/папка xcodebuild … test`); записи в репозиторий
/// не попадают. Рядом с transcript.json — reference.txt (что сказано, первая строка `# язык: ru|en` по желанию).
/// Печатает WER, долю верно выбранного языка и задержки в /tmp/zorko-speech-replay.txt.
@Suite(.timeLimit(.minutes(1))) struct SpeechRecordingReplayTests {
    static let recordings: [URL] = (ProcessInfo.processInfo.environment["ZORKO_SPEECH_RECORDINGS"] ?? "")
        .split(separator: ":").flatMap { path -> [URL] in
            let url = URL(fileURLWithPath: String(path))
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(SpeechRecording.transcriptFile).path) {
                return [url]
            }
            let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            return children.filter {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(SpeechRecording.transcriptFile).path)
            }.sorted { $0.path < $1.path }
        }

    @Test(.enabled(if: !SpeechRecordingReplayTests.recordings.isEmpty, "нужен путь к записям речи"))
    func ownerRecordings() throws {
        var report: [String] = []
        var total = WordErrorRate.zero
        for folder in Self.recordings {
            let recording = try SpeechRecording.decode(Data(contentsOf: folder.appendingPathComponent(SpeechRecording.transcriptFile)))
            let reference = try? String(contentsOf: folder.appendingPathComponent("reference.txt"), encoding: .utf8)
            let replay = SpeechReplay.run(recording, reference: reference)
            total += replay.wer ?? .zero
            report.append(replay.text(title: folder.lastPathComponent))
        }
        report.append(String(format: "Всего WER: %.1f %% на %d слов", total.rate * 100, total.words))
        let text = report.joined(separator: "\n\n")
        print(text)
        try text.write(toFile: "/tmp/zorko-speech-replay.txt", atomically: true, encoding: .utf8)
    }
}
