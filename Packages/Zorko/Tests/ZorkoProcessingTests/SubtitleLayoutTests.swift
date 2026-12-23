import Foundation
import Testing
@testable import ZorkoProcessing

/// Раскладка субтитров на синтетике: ширина — 2 % кадра на букву (строка 0,8 — 40 букв), время подставное.
@Suite(.timeLimit(.minutes(1))) struct SubtitleLayoutTests {
    static func measure(_ text: String) -> Double {
        Double(text.count) * 0.02
    }

    func frame(_ layout: inout SubtitleLayout, at now: TimeInterval) -> SubtitleFrame {
        layout.frame(now: now, measure: Self.measure)
    }

    /// Кириллица и латиница переносятся по словам, строки не шире 40 букв.
    @Test func wrapsCyrillicAndLatin() {
        let russian = "Съешь же ещё этих мягких французских булок да выпей чаю".split(separator: " ").map(String.init)
        let lines = SubtitleLayout.wrap(russian, maxWidth: 0.8, measure: Self.measure)
        #expect(lines.map(\.text) == ["Съешь же ещё этих мягких французских", "булок да выпей чаю"])
        #expect(lines.map(\.wordCount) == [6, 4])
        let english = "The quick brown fox jumps over the lazy dog again and again".split(separator: " ").map(String.init)
        let wrapped = SubtitleLayout.wrap(english, maxWidth: 0.8, measure: Self.measure)
        #expect(wrapped.allSatisfy { $0.text.count <= 40 })
        #expect(wrapped.map(\.text).joined(separator: " ") == english.joined(separator: " "))
    }

    /// Слово длиннее строки режется по буквам; хвост продолжает строку со следующими словами.
    @Test func longWordIsSplit() {
        let word = String(repeating: "д", count: 50)
        let lines = SubtitleLayout.wrap(["да", word, "нет"], maxWidth: 0.8, measure: Self.measure)
        #expect(lines.map(\.text) == ["да", String(repeating: "д", count: 40), String(repeating: "д", count: 10) + " нет"])
        #expect(lines.map(\.wordCount) == [1, 1, 1])
    }

    /// Видны две последние строки: старые слова уходят вверх и забываются.
    @Test func atMostTwoLines() {
        var layout = SubtitleLayout()
        for index in 0 ..< 12 {
            layout.apply(text: "слово\(index) ещё", isFinal: true, now: Double(index) * 0.1)
        }
        let shown = frame(&layout, at: 1.2)
        #expect(shown.lines.count == 2)
        #expect(shown.lines.last?.hasSuffix("слово11 ещё") == true)
        #expect(shown.lines.allSatisfy { $0.count <= 40 })
        // Забытые слова не возвращаются: раскладка та же.
        #expect(frame(&layout, at: 1.25) == shown)
    }

    /// Промежуточный вариант заменяется следующим, финал с тем же текстом — те же строки (не мигает).
    @Test func partialReplacedByFinalWithoutFlicker() {
        var layout = SubtitleLayout()
        layout.apply(text: "привет как", isFinal: false, now: 0)
        #expect(frame(&layout, at: 0).lines == ["привет как"])
        layout.apply(text: "привет как дела", isFinal: false, now: 0.3)
        let partial = frame(&layout, at: 0.3)
        layout.apply(text: "привет как дела", isFinal: true, now: 0.5)
        #expect(frame(&layout, at: 0.5) == partial)
        layout.apply(text: "хорошо", isFinal: false, now: 0.8)
        #expect(frame(&layout, at: 0.8).lines == ["привет как дела хорошо"])
    }

    /// После 3 с тишины надпись за 0,5 с гаснет, следующая фраза — с чистой строки.
    @Test func fadesAfterSilence() {
        var layout = SubtitleLayout()
        layout.apply(text: "до свидания", isFinal: true, now: 10)
        #expect(frame(&layout, at: 12.9).opacity == 1)
        #expect(abs(frame(&layout, at: 13.25).opacity - 0.5) < 1e-9)
        #expect(frame(&layout, at: 13.5) == .empty)
        #expect(!frame(&layout, at: 14).isVisible)
        layout.apply(text: "hello", isFinal: false, now: 20)
        #expect(frame(&layout, at: 20) == SubtitleFrame(lines: ["hello"], opacity: 1))
    }

    /// Фраза после долгой паузы начинается с чистой строки, даже если кадров между ними не было.
    @Test func newPhraseAfterPauseStartsClean() {
        var layout = SubtitleLayout()
        layout.apply(text: "первая", isFinal: true, now: 0)
        layout.apply(text: "вторая", isFinal: true, now: 5)
        #expect(frame(&layout, at: 5).lines == ["вторая"])
    }

    /// Выключили — пусто.
    @Test func clear() {
        var layout = SubtitleLayout()
        layout.apply(text: "текст", isFinal: false, now: 0)
        layout.clear()
        #expect(frame(&layout, at: 0) == .empty)
    }
}
