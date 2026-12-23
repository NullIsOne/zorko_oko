import Foundation
import Testing
import ZvonkoTestSupport
@testable import ZvonkoSpeech

/// Автоопределение ru/en на фейковых результатах распознавателей; время — подставное.
@Suite(.timeLimit(.minutes(1))) struct LanguageChooserTests {
    func update(_ text: String, _ language: SpeechLanguage, final: Bool = false, confidence: Double? = nil,
                start: TimeInterval = 0) -> TranscriptUpdate {
        FakeSpeechTranscriber.update(text, language: language, isFinal: final, confidence: confidence, start: start)
    }

    /// Сначала русский: его промежуточные варианты показываются, английские — нет.
    @Test func partialsOfCurrentLanguageOnly() {
        var chooser = LanguageChooser()
        #expect(chooser.receive(update("привет", .russian), now: 0).map(\.text) == ["привет"])
        #expect(chooser.receive(update("pre vet", .english), now: 0).isEmpty)
    }

    /// Оба дали финал: язык — у кого уверенность выше; дальше показываются варианты нового языка.
    @Test func confidenceDecides() {
        var chooser = LanguageChooser()
        #expect(chooser.receive(update("хау ар ю", .russian, final: true, confidence: 0.4), now: 1).isEmpty)
        let shown = chooser.receive(update("how are you", .english, final: true, confidence: 0.9), now: 1.2)
        #expect(shown.map(\.text) == ["how are you"])
        #expect(shown.first?.isFinal == true)
        #expect(shown.first?.decision?.reason == .confidence)
        #expect(shown.first?.decision?.confidence == [.russian: 0.4, .english: 0.9])
        #expect(chooser.current == .english)
        #expect(chooser.receive(update("fine", .english, start: 1), now: 1.5).map(\.text) == ["fine"])
        #expect(chooser.receive(update("файн", .russian, start: 1), now: 1.5).isEmpty)
    }

    /// Уверенность одинаковая: решает язык текста. Русский распознаватель английские слова пишет латиницей.
    @Test func textDecidesOnEqualConfidence() {
        var chooser = LanguageChooser()
        _ = chooser.receive(update("Hello how are you doing today", .russian, final: true, confidence: 0.6), now: 1)
        let shown = chooser.receive(update("Hello how are you doing today", .english, final: true, confidence: 0.62),
                                    now: 1)
        #expect(shown.first?.language == .english)
        #expect(shown.first?.decision?.reason == .text)
        #expect((shown.first?.decision?.textScore[.english] ?? 0) > 0.5)
    }

    /// Ничего не различает (оба без уверенности, в тексте одни цифры) — остаётся прежний язык.
    @Test func previousLanguageWhenUndecided() {
        var chooser = LanguageChooser()
        _ = chooser.receive(update("42", .russian, final: true), now: 1)
        let shown = chooser.receive(update("42", .english, final: true), now: 1)
        #expect(shown.first?.language == .russian)
        #expect(shown.first?.decision?.reason == .previous)
    }

    /// Промежуточный вариант со временем слов (у настоящих распознавателей оно есть).
    func partial(_ text: String, _ language: SpeechLanguage, confidence: Double? = nil,
                 start: TimeInterval = 0) -> TranscriptUpdate {
        var result = update(text, language, final: true, confidence: confidence, start: start)
        result.isFinal = false
        return result
    }

    /// Русский фразу не закрывает, английский закрывает: фраза берётся из промежуточного русского, а следующие
    /// его варианты и следующая фраза — без уже показанных слов (смешанная речь 23.12 повторяла начало трижды).
    @Test func partialWinnerTrimmedAfterCommit() {
        var chooser = LanguageChooser()
        #expect(chooser.receive(partial("так коллеги давайте", .russian), now: 0.5).map(\.text) == ["так коллеги давайте"])
        #expect(chooser.receive(update("so colleagues", .english, final: true, confidence: 0.2), now: 1).isEmpty)
        #expect(chooser.tick(now: 2).isEmpty)
        #expect(chooser.tick(now: 3).map(\.text) == ["так коллеги давайте"])
        #expect(abs(chooser.committedEnd - 0.9) < 1e-9)

        // Русский прислал фразу целиком с начала: показывается только новое.
        let grown = chooser.receive(partial("так коллеги давайте быстро пробежимся", .russian), now: 3.5)
        #expect(grown.map(\.text) == ["быстро пробежимся"])
        // Только старое — показывать нечего.
        #expect(chooser.receive(partial("так коллеги", .russian), now: 3.6).isEmpty)
        _ = chooser.receive(partial("так коллеги давайте быстро пробежимся", .russian), now: 3.7)

        #expect(chooser.receive(update("fast run", .english, final: true, confidence: 0.2, start: 0.9), now: 4).isEmpty)
        #expect(chooser.tick(now: 5).isEmpty)
        let next = chooser.tick(now: 6)
        #expect(next.map(\.text) == ["быстро пробежимся"])
        #expect(next.first?.language == .russian)
    }

    /// Длинный русский промежуточный вариант не заменяется коротким английским финалом того же звука, даже более
    /// уверенным (смешанная речь 23.12: «. Any questions» стёр хвост из 15 слов).
    @Test func shortFinalDoesNotReplaceLongPartial() {
        var chooser = LanguageChooser()
        let tail = "лучше потестим ещё пару дней ок если вопросов нет то всем спасибо до завтра"
        #expect(chooser.receive(partial(tail, .russian, confidence: 0.58), now: 0.5).map(\.text) == [tail])
        #expect(chooser.receive(update(". Any questions", .english, final: true, confidence: 0.76, start: 3.3),
                                now: 1).isEmpty)
        // Победил русский, финала у него нет: ждём его до 2 × finalWait, потом берём вариант.
        #expect(chooser.tick(now: 2).isEmpty)
        let shown = chooser.tick(now: 3)
        #expect(shown.map(\.text) == [tail])
        #expect(shown.first?.language == .russian)
        #expect(shown.first?.decision?.reason == .coverage)
        #expect(chooser.current == .russian)
        #expect(abs(chooser.committedEnd - 4.2) < 1e-9)
    }

    /// Слов сравнимо — решает уверенность, как раньше.
    @Test func comparableLengthsUseConfidence() {
        var chooser = LanguageChooser()
        _ = chooser.receive(update("ну давай сделаем так", .russian, final: true, confidence: 0.4), now: 1)
        let shown = chooser.receive(update("let's do it", .english, final: true, confidence: 0.9), now: 1)
        #expect(shown.first?.language == .english)
        #expect(shown.first?.decision?.reason == .confidence)
    }

    /// Остановка: невыбранная фраза решается сразу, последний промежуточный вариант становится финалом.
    @Test func flushKeepsShownText() {
        var chooser = LanguageChooser()
        _ = chooser.receive(update("раз два", .russian, final: true, confidence: 0.9), now: 1)
        _ = chooser.receive(partial("три четыре", .russian, start: 0.6), now: 1.1)
        let flushed = chooser.flush()
        #expect(flushed.map(\.text) == ["раз два", "три четыре"])
        #expect(flushed.map(\.isFinal) == [true, true])
        #expect(chooser.flush().isEmpty)

        var partialOnly = LanguageChooser()
        _ = partialOnly.receive(partial("добрый день коллеги", .russian), now: 0.5)
        _ = partialOnly.receive(partial("good day", .english), now: 0.5)
        let tail = partialOnly.flush()
        #expect(tail.map(\.text) == ["добрый день коллеги"])
        #expect(tail.first?.language == .russian)
    }

    /// Второй финала не дал: ждём `finalWait`, потом показываем то, что есть.
    @Test func singleFinalAfterWait() {
        var chooser = LanguageChooser()
        #expect(chooser.receive(update("добрый день", .russian, final: true, confidence: 0.9), now: 10).isEmpty)
        #expect(chooser.tick(now: 10.5).isEmpty)
        let shown = chooser.tick(now: 11)
        #expect(shown.map(\.text) == ["добрый день"])
        #expect(shown.first?.decision?.reason == .single)
        #expect(chooser.tick(now: 12).isEmpty)
    }

    /// Пока решается прошлая фраза, новые варианты придерживаются, чтобы не встать раньше её финала.
    @Test func partialsHeldWhileDeciding() {
        var chooser = LanguageChooser()
        _ = chooser.receive(update("раз два", .russian, final: true, confidence: 0.9), now: 1)
        #expect(chooser.receive(update("три", .russian, start: 0.6), now: 1.1).isEmpty)
        #expect(chooser.tick(now: 2).map(\.text) == ["раз два"])
        #expect(chooser.receive(update("три четыре", .russian, start: 0.6), now: 2.1).map(\.text) == ["три четыре"])
    }

    /// Фразы распознаватели режут по-разному: уже показанный звук второй раз не показывается.
    @Test func overlappingFinalsTrimmed() {
        var chooser = LanguageChooser()
        // Русский: 0–1,8 с; английский финала не дал.
        _ = chooser.receive(update("раз два три четыре пять шесть", .russian, final: true, confidence: 0.9), now: 2)
        #expect(chooser.tick(now: 3).count == 1)
        #expect(abs(chooser.committedEnd - 1.8) < 1e-9)
        // Английский финал 0–0,9 с целиком из показанного — выпадает.
        _ = chooser.receive(update("one two three", .english, final: true, confidence: 0.3), now: 3.1)
        #expect(chooser.tick(now: 5).isEmpty)
        // Английский 1,5–2,7 с: показан только хвост после 1,8 с.
        _ = chooser.receive(update("six seven eight nine", .english, final: true, confidence: 0.3, start: 1.5), now: 5)
        let shown = chooser.tick(now: 6)
        #expect(shown.map(\.text) == ["seven eight nine"])
    }

    /// Победил язык, у которого есть только промежуточный вариант: ждём его финала ещё, потом берём вариант.
    @Test func partialWinnerWaitsForItsFinal() {
        var chooser = LanguageChooser(initial: .english)
        _ = chooser.receive(update("Hello how are you doing today", .english, start: 0), now: 0.5)
        _ = chooser.receive(update("Hello how are you doing today", .russian, final: true), now: 1)
        // Русский текст латиницей — победил английский, но его финала нет: ждём до 2 × finalWait.
        #expect(chooser.tick(now: 2).isEmpty)
        let english = update("Hello how are you doing today", .english, final: true)
        #expect(chooser.receive(english, now: 2.2).map(\.language) == [.english])
    }

    /// Смена языка на русский после английского — тоже по уверенности.
    @Test func switchesBack() {
        var chooser = LanguageChooser(initial: .english)
        _ = chooser.receive(update("как дела", .russian, final: true, confidence: 0.95), now: 1)
        let shown = chooser.receive(update("cock delay", .english, final: true, confidence: 0.3), now: 1)
        #expect(shown.first?.language == .russian)
        #expect(chooser.current == .russian)
    }
}

/// Двуязычный распознаватель на двух фейках: один поток наружу, ожидание финала — по часам на кусках звука.
@Suite(.timeLimit(.minutes(1))) struct BilingualTranscriberTests {
    @Test func mergesAndDecides() async throws {
        let russian = FakeSpeechTranscriber(language: .russian)
        let english = FakeSpeechTranscriber(language: .english)
        let clock = SpeechTestClock()
        let bilingual = BilingualTranscriber(russian: russian, english: english) { clock.now }
        var updates = try await bilingual.start().makeAsyncIterator()
        #expect(russian.isRunning && english.isRunning)

        russian.emit("привет", isFinal: false)
        #expect(await updates.next()?.text == "привет")

        russian.emit("привет мир", isFinal: true, confidence: 0.9)
        english.emit("pre fit me", isFinal: true, confidence: 0.2)
        let final = await updates.next()
        #expect(final?.text == "привет мир")
        #expect(final?.isFinal == true)
        #expect(bilingual.currentLanguage == .russian)

        // Звук идёт в оба распознавателя.
        bilingual.append([Float](repeating: 0, count: 160))
        #expect(russian.samples == 160 && english.samples == 160)

        // Только английский финал: решение по часам, когда приходит звук.
        english.emit("hello there", isFinal: true, confidence: 0.8, start: 1)
        try await waitUntil { bilingual.isDeciding }
        clock.now = 1.5
        bilingual.append([0])
        clock.now = 2
        bilingual.append([0])
        let single = await updates.next()
        #expect(single?.text == "hello there")
        #expect(single?.decision?.reason == .single)

        bilingual.finishPhrase()
        #expect(russian.calls.contains(.finishPhrase) && english.calls.contains(.finishPhrase))
        await bilingual.stop()
        #expect(await updates.next() == nil)
        #expect(!russian.isRunning && !english.isRunning)
    }

    /// Остановка: последний показанный текст приходит финалом до конца потока.
    @Test func stopKeepsLastText() async throws {
        let russian = FakeSpeechTranscriber(language: .russian)
        let english = FakeSpeechTranscriber(language: .english)
        let bilingual = BilingualTranscriber(russian: russian, english: english) { 0 }
        var updates = try await bilingual.start().makeAsyncIterator()
        russian.emit("до завтра", isFinal: false)
        #expect(await updates.next()?.text == "до завтра")
        await bilingual.stop()
        let last = await updates.next()
        #expect(last?.text == "до завтра")
        #expect(last?.isFinal == true)
        #expect(await updates.next() == nil)
    }

    /// Модели одного языка нет — распознавание не начинается, второй распознаватель остановлен.
    @Test func startFailureStopsBoth() async {
        let russian = FakeSpeechTranscriber(language: .russian)
        let english = FakeSpeechTranscriber(language: .english, error: .modelMissing(.english))
        let bilingual = BilingualTranscriber(russian: russian, english: english)
        await #expect(throws: SpeechTranscriberError.modelMissing(.english)) {
            _ = try await bilingual.start()
        }
        #expect(!russian.isRunning)
        #expect(russian.calls.last == .stop)
    }

    /// Ждать условия не дольше 2 с, отдавая очередь задачам-читателям.
    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

/// Подставные часы.
final class SpeechTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimeInterval = 0

    var now: TimeInterval {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
