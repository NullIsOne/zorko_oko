import CoreGraphics
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Субтитры в кадре по подставным часам. Рисование — вне общего пула (`offPool`).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SubtitleRendererTests {
    static let all = CGRect(x: 0, y: 0, width: 640, height: 360)
    static let bottom = CGRect(x: 0, y: 250, width: 640, height: 110)
    static let top = CGRect(x: 0, y: 0, width: 640, height: 110)

    static func black() throws -> CVPixelBuffer {
        try SyntheticFrames.make(width: 640, height: 360) { _, _ in (0, 0, 0) }
    }

    /// Нет текста — кадр не трогается; фраза — внизу по центру; после 3 с тишины и угасания — снова чисто.
    @Test func appearsAtBottomAndFades() async throws {
        let time = Box<TimeInterval>(10)
        let renderer = SubtitleRenderer(clock: { time.value })
        try await offPool("субтитры") {
            #expect(try ReactionRendererTests.lit(renderer.render(Self.black()), Self.all) == 0)
            renderer.apply(text: "Привет, это Зорко", isFinal: false)
            time.value = 10.2
            let shown = try renderer.render(Self.black())
            #expect(try ReactionRendererTests.lit(shown, Self.bottom) > 200)
            #expect(try ReactionRendererTests.lit(shown, Self.top) == 0)
            time.value = 13.6
            #expect(!renderer.isVisible(width: 640, height: 360))
            #expect(try ReactionRendererTests.lit(renderer.render(Self.black()), Self.all) == 0)
        }
    }

    /// Положение «вверху»; цвет текста из настройки доходит до кадра.
    @Test func topPositionAndColor() async throws {
        let time = Box<TimeInterval>(0)
        let renderer = SubtitleRenderer(clock: { time.value })
        var style = SubtitleStyle()
        style.position = .top
        style.textColor = OverlayColor(red: 1, green: 0, blue: 0)
        style.plateColor = OverlayColor.black.withAlpha(0)
        renderer.style = style
        try await offPool("субтитры вверху") {
            renderer.apply(text: "Hello there", isFinal: true)
            let shown = try renderer.render(Self.black())
            #expect(try ReactionRendererTests.lit(shown, Self.top) > 100)
            #expect(try ReactionRendererTests.lit(shown, Self.bottom) == 0)
            var red = 0, green = 0
            for y in stride(from: 0, to: 110, by: 2) {
                for x in stride(from: 0, to: 640, by: 2) {
                    let pixel = try SyntheticFrames.pixel(shown, x, y)
                    red += pixel[0] > 150 && pixel[1] < 80 ? 1 : 0
                    green += pixel[1] > 150 ? 1 : 0
                }
            }
            #expect(red > 50)
            #expect(green == 0)
        }
    }

    /// Две строки длинной фразы на 1280×720 — лучший проход быстрее 4 мс (цель — до 2 мс; запас на раннер CI).
    @Test func fitsFrameBudget() async throws {
        let time = Box<TimeInterval>(0)
        let renderer = SubtitleRenderer(clock: { time.value })
        let best = try await offPool("бюджет субтитров") {
            let frame = try SyntheticFrames.bars(width: 1280, height: 720)
            renderer.apply(text: "Съешь же ещё этих мягких французских булок да выпей чаю, and then the quick brown fox",
                           isFinal: false)
            for _ in 0 ..< 3 {
                _ = renderer.render(frame)
            }
            return EffectPerformanceTests.bestMilliseconds(runs: 10) {
                _ = renderer.render(frame)
            }
        }
        print("subtitles \(best) ms")
        #expect(best < 4, "субтитры \(best) мс")
    }

    /// Зеркальное превью: кадр выхода тот же, надпись в превью не отражена — совпадает с обычным превью на том же
    /// месте, а не с отражённым.
    @Test func mirroredPreviewKeepsSubtitlesReadable() async throws {
        let (outputs, previews) = try await offPool("превью с субтитрами") { () -> ([Data], [CGImage]) in
            let frame = try Self.black()
            var outputs: [Data] = []
            var previews: [CGImage] = []
            for mirrored in [false, true] {
                let time = Box<TimeInterval>(0)
                let subtitles = SubtitleRenderer(clock: { time.value })
                subtitles.apply(text: "Зорко 123 Oko", isFinal: true)
                let sink = FakeFrameSink(formats: [.hd720])
                // Часы конвейера настоящие: превью собирается не чаще раза в 0,1 с от старта.
                let pipeline = FramePipeline(sink: sink, subtitles: subtitles)
                pipeline.outputFormat = .hd720
                pipeline.mirrorsPreview = mirrored
                let preview = Box<CGImage?>(nil)
                pipeline.onPreview = { image in preview.value = image }
                pipeline.push(VideoFrame(pixelBuffer: frame))
                pipeline.waitUntilIdle()
                outputs.append(try FramePipelineTests.bytes(#require(sink.lastBuffer)))
                previews.append(try #require(preview.value))
            }
            return (outputs, previews)
        }
        #expect(outputs[0] == outputs[1])
        let plain = try FramePipelineTests.green(previews[0]), flipped = try FramePipelineTests.green(previews[1])
        var lit = 0, same = 0, reflected = 0
        for y in 180 ..< 270 {
            for x in 0 ..< 480 {
                let value = plain(x, y)
                lit += value > 128 ? 1 : 0
                same += abs(value - flipped(x, y))
                reflected += abs(value - flipped(479 - x, y))
            }
        }
        #expect(lit > 100)
        #expect(same * 5 < reflected)
    }

    /// Два одинаковых рендера: один с «Буквами изо рта», второй без (распознавание «не слушает» — рот не нужен).
    static func pair(_ time: Box<TimeInterval>) -> (letters: SubtitleRenderer, plain: SubtitleRenderer) {
        var style = SubtitleStyle()
        style.plateColor = OverlayColor.black.withAlpha(0)
        let letters = SubtitleRenderer(clock: { time.value })
        let plain = SubtitleRenderer(clock: { time.value })
        letters.style = style
        plain.style = style
        letters.isListening = true
        return (letters, plain)
    }

    /// Буквы изо рта: новое слово сначала у рта (в строке его ещё нет), через 0,7 с — на месте, кадр как без полёта.
    @Test func lettersFlyFromMouthAndLand() async throws {
        let time = Box<TimeInterval>(0)
        let (letters, plain) = Self.pair(time)
        // Рот в долях кадра выхода, y снизу: 0,6 — на 144-й строке пикселей сверху.
        letters.mouth = CGPoint(x: 0.5, y: 0.6)
        #expect(letters.wantsMouth && !plain.wantsMouth)
        try await offPool("буквы изо рта") {
            letters.apply(text: "Привет", isFinal: false)
            plain.apply(text: "Привет", isFinal: false)
            _ = try letters.render(Self.black())
            time.value = 0.15
            let flying = try letters.render(Self.black())
            let landed = try plain.render(Self.black())
            let mouthArea = CGRect(x: 160, y: 60, width: 320, height: 170)
            #expect(try ReactionRendererTests.lit(landed, Self.bottom) > 100)
            #expect(try ReactionRendererTests.lit(flying, Self.bottom) * 4 < ReactionRendererTests.lit(landed, Self.bottom))
            #expect(try ReactionRendererTests.lit(flying, mouthArea) > 10)
            #expect(try ReactionRendererTests.lit(landed, mouthArea) == 0)
            #expect(letters.letterStats.flying > 0)
            #expect(letters.letterStats.words.launched == 1)
            time.value = 1
            #expect(try FramePipelineTests.bytes(letters.render(Self.black()))
                == FramePipelineTests.bytes(plain.render(Self.black())))
            #expect(letters.letterStats.flying == 0)
        }
    }

    /// Распознаватель поправил летящее слово («вы» → «выноси»): буквы летят дальше у рта, в строке слова ещё нет.
    @Test func revisedWordKeepsFlying() async throws {
        let time = Box<TimeInterval>(0)
        let (letters, plain) = Self.pair(time)
        letters.mouth = CGPoint(x: 0.5, y: 0.6)
        try await offPool("поправленное слово летит") {
            letters.apply(text: "вы", isFinal: false)
            _ = try letters.render(Self.black())
            time.value = 0.1
            letters.apply(text: "выноси", isFinal: false)
            plain.apply(text: "выноси", isFinal: false)
            _ = try letters.render(Self.black())
            time.value = 0.2
            let flying = try letters.render(Self.black())
            let landed = try plain.render(Self.black())
            #expect(try ReactionRendererTests.lit(flying, CGRect(x: 160, y: 60, width: 320, height: 170)) > 10)
            #expect(try ReactionRendererTests.lit(flying, Self.bottom) * 4 < ReactionRendererTests.lit(landed, Self.bottom))
            #expect(letters.letterStats.words.launched == 1)
        }
    }

    /// Без лица в кадре слово сразу в строке; «Буквы изо рта» выключены — тоже без анимации.
    @Test func noFaceOrDisabledGoesStraightToLine() async throws {
        let time = Box<TimeInterval>(0)
        let (noFace, plain) = Self.pair(time)
        let (disabled, _) = Self.pair(time)
        disabled.mouth = CGPoint(x: 0.5, y: 0.6)
        disabled.style.lettersFromMouth = false
        #expect(!disabled.wantsMouth)
        try await offPool("буквы без лица") {
            for renderer in [noFace, plain, disabled] {
                renderer.apply(text: "Привет мир", isFinal: true)
            }
            time.value = 0.05
            let expected = try FramePipelineTests.bytes(plain.render(Self.black()))
            #expect(try FramePipelineTests.bytes(noFace.render(Self.black())) == expected)
            #expect(try FramePipelineTests.bytes(disabled.render(Self.black())) == expected)
        }
        #expect(noFace.letterStats.words.noFace == 2)
        #expect(disabled.letterStats.words == LetterFlights.Stats())
    }

    /// Быстрая речь на 1280×720: новое слово каждые 2 кадра (15 слов в секунду), 5 с по 30 к/с. Букв в полёте
    /// не больше лимита (слова, ушедшие за верхнюю строку, перестают лететь, поэтому до него доходит редко); лучший кадр с летящими буквами быстрее 4 мс (цель — до 2 мс; запас на раннер CI).
    @Test func lettersFitFrameBudget() async throws {
        let time = Box<TimeInterval>(0)
        let (letters, _) = Self.pair(time)
        letters.mouth = CGPoint(x: 0.45, y: 0.55)
        let limit = LetterFlights().configuration.maxLetters
        let (durations, worstFlying) = try await offPool("бюджет букв") { () -> ([Double], Int) in
            let frame = try SyntheticFrames.bars(width: 1280, height: 720)
            let words = "Съешь же ещё этих мягких французских булок да выпей чаю and then the quick brown fox jumps"
                .split(separator: " ").map(String.init)
            var durations: [Double] = []
            var worstFlying = 0
            for index in 0 ..< 150 {
                time.value = Double(index) / 30
                if index % 2 == 0 {
                    letters.apply(text: (0 ... index / 2).map { words[$0 % words.count] }.joined(separator: " "),
                                  isFinal: false)
                }
                let started = ProcessInfo.processInfo.systemUptime
                _ = letters.render(frame)
                durations.append(ProcessInfo.processInfo.systemUptime - started)
                worstFlying = max(worstFlying, letters.letterStats.flying)
            }
            return (durations, worstFlying)
        }
        let busy = durations.dropFirst(10)
        let average = busy.reduce(0, +) / Double(busy.count) * 1000
        let best = (busy.min() ?? 0) * 1000
        let worst = (busy.max() ?? 0) * 1000
        print(String(format: "letters avg %.2f ms, best %.2f ms, worst %.2f ms, flying max %d", average, best, worst,
                     worstFlying))
        #expect(worstFlying <= limit)
        #expect(worstFlying > limit / 2)
        #expect(best < 4, "буквы \(best) мс")
    }

    /// Поверх «Скоро вернусь» и затемнения субтитров не видно.
    @Test func notOverPlaceholder() async throws {
        let time = Box<TimeInterval>(0)
        let subtitles = SubtitleRenderer(clock: { time.value })
        try await offPool("субтитры и затемнение") {
            let sink = FakeFrameSink(formats: [.hd720])
            let pipeline = FramePipeline(sink: sink, subtitles: subtitles) { time.value }
            pipeline.outputFormat = .hd720
            subtitles.apply(text: "Скоро вернусь", isFinal: true)
            pipeline.setDimmed(true)
            time.value = 2
            pipeline.push(VideoFrame(pixelBuffer: try SyntheticFrames.make(width: 640, height: 360) { _, _ in (0, 0, 0) }))
            pipeline.waitUntilIdle()
            let output = try #require(sink.lastBuffer)
            #expect(try ReactionRendererTests.lit(output, CGRect(x: 0, y: 500, width: 1280, height: 220)) == 0)
        }
    }
}
