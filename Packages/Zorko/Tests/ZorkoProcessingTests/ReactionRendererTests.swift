import CoreGraphics
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Реакции в кадре по подставным часам. Рисование в кадр — вне общего пула (`offPool`).
@Suite(.serialized, .timeLimit(.minutes(1))) struct ReactionRendererTests {
    static let source = CGSize(width: 640, height: 480)

    /// Чёрный кадр выхода 640×360.
    static func black() throws -> CVPixelBuffer {
        try SyntheticFrames.make(width: 640, height: 360) { _, _ in (0, 0, 0) }
    }

    /// Сколько пикселей в прямоугольнике (пиксели выхода, начало слева сверху) не чёрные.
    static func lit(_ buffer: CVPixelBuffer, _ rect: CGRect) throws -> Int {
        var count = 0
        for y in stride(from: Int(rect.minY), to: Int(rect.maxY), by: 2) {
            for x in stride(from: Int(rect.minX), to: Int(rect.maxX), by: 2) where try SyntheticFrames.pixel(buffer, x, y).max() ?? 0 > 40 {
                count += 1
            }
        }
        return count
    }

    /// Кадр с реакциями на свежем чёрном кадре выхода.
    static func frame(_ renderer: ReactionRenderer) throws -> CVPixelBuffer {
        renderer.render(try black(), sourceSize: source)
    }

    static let all = CGRect(x: 0, y: 0, width: 640, height: 360)

    /// Нет реакций — кадр не трогается; 👍 у руки — пиксели вокруг руки, после 2,5 с — снова чисто.
    @Test func thumbsUpAppearsAndDisappears() async throws {
        let time = Box<TimeInterval>(10)
        let renderer = ReactionRenderer(clock: { time.value })
        try await offPool("реакция 👍") {
            let before = try Self.lit(Self.frame(renderer), Self.all)
            #expect(before == 0)
            renderer.trigger(.thumbsUp, at: CGPoint(x: 0.3, y: 0.5))
            #expect(renderer.isActive)
            time.value = 10.5
            let shown = try Self.frame(renderer)
            // Рука в 0,3 ширины источника → x = 192 в выходе 640×360, по высоте середина.
            let aroundHand = try Self.lit(shown, CGRect(x: 132, y: 120, width: 120, height: 120))
            let farCorner = try Self.lit(shown, CGRect(x: 480, y: 0, width: 160, height: 100))
            #expect(aroundHand > 100)
            #expect(farCorner == 0)
            time.value = 12.6
            #expect(!renderer.isActive)
            let after = try Self.lit(Self.frame(renderer), Self.all)
            #expect(after == 0)
        }
    }

    /// Салют из точки хлопка: искры вокруг неё, потом второй и третий залп выше по сторонам; через 2,2 с — чисто.
    @Test func fireworksAroundClap() async throws {
        let time = Box<TimeInterval>(0)
        let renderer = ReactionRenderer(clock: { time.value })
        try await offPool("салют") {
            // Хлопок в середине источника → (320, 180) в выходе 640×360.
            renderer.trigger(.fireworks, at: CGPoint(x: 0.5, y: 0.5))
            time.value = 0.3
            let first = try Self.frame(renderer)
            #expect(try Self.lit(first, CGRect(x: 200, y: 60, width: 240, height: 240)) > 40)
            #expect(try Self.lit(first, CGRect(x: 0, y: 0, width: 120, height: 360)) == 0)
            time.value = 1.0
            let later = try Self.frame(renderer)
            // Второй залп — выше и левее (0,22 высоты кадра = 79 px), третий — выше и правее.
            #expect(try Self.lit(later, CGRect(x: 160, y: 40, width: 120, height: 120)) > 20)
            #expect(try Self.lit(later, CGRect(x: 360, y: 30, width: 120, height: 120)) > 20)
            time.value = 2.3
            #expect(!renderer.isActive)
            let after = try Self.lit(Self.frame(renderer), Self.all)
            #expect(after == 0)
        }
    }

    /// То, что держится: 🍔 виден у места, двигается вслед за ним и гаснет за 0,3 с после отпускания.
    @Test func stickerHoldsAndFades() async throws {
        let time = Box<TimeInterval>(10)
        let renderer = ReactionRenderer(clock: { time.value })
        try await offPool("стикер") {
            renderer.showSticker(.emoji("🍔"), at: CGPoint(x: 0.3, y: 0.5), size: 0.3)
            time.value = 10.5
            let left = try Self.frame(renderer)
            #expect(try Self.lit(left, CGRect(x: 132, y: 120, width: 120, height: 120)) > 100)
            #expect(try Self.lit(left, CGRect(x: 400, y: 120, width: 120, height: 120)) == 0)
            renderer.showSticker(.emoji("🍔"), at: CGPoint(x: 0.7, y: 0.5), size: 0.3)
            let right = try Self.frame(renderer)
            #expect(try Self.lit(right, CGRect(x: 400, y: 120, width: 120, height: 120)) > 100)
            renderer.hideSticker()
            #expect(renderer.isActive)
            time.value = 10.9
            #expect(!renderer.isActive)
            #expect(try Self.lit(Self.frame(renderer), Self.all) == 0)
        }
    }

    /// Раздавленное сжимается за 0,3 с, а на его месте вспыхивают искры.
    @Test func crushedStickerShrinksWithSparks() async throws {
        let time = Box<TimeInterval>(10)
        let renderer = ReactionRenderer(clock: { time.value })
        try await offPool("раздавлено") {
            renderer.showSticker(.emoji("🍎"), at: CGPoint(x: 0.5, y: 0.5), size: 0.3)
            time.value = 10.5
            let whole = try Self.lit(Self.frame(renderer), Self.all)
            renderer.crushSticker()
            time.value = 10.65
            let half = try Self.lit(Self.frame(renderer), CGRect(x: 230, y: 130, width: 180, height: 100))
            #expect(half > 0)
            #expect(half < whole)
            time.value = 11
            #expect(renderer.isActive)
            #expect(try Self.lit(Self.frame(renderer), Self.all) > 0)
            time.value = 12
            #expect(!renderer.isActive)
        }
    }

    /// Отражённый 👍 — зеркальная копия обычного относительно руки (после вспышки частиц, на 1,5 с).
    @Test func mirroredThumbsUp() async throws {
        let time = Box<TimeInterval>(10)
        let plain = ReactionRenderer(clock: { time.value }), mirrored = ReactionRenderer(clock: { time.value })
        try await offPool("отражённый 👍") {
            plain.trigger(.thumbsUp, at: CGPoint(x: 0.5, y: 0.5))
            mirrored.trigger(.thumbsUp, at: CGPoint(x: 0.5, y: 0.5), mirrored: true)
            time.value = 11.5
            let first = try Self.frame(plain), second = try Self.frame(mirrored)
            var lit = 0, flipped = 0, same = 0
            for y in stride(from: 60, to: 300, by: 2) {
                for x in stride(from: 160, to: 480, by: 2) {
                    let a = try SyntheticFrames.pixel(first, x, y).max() ?? 0 > 40
                    let b = try SyntheticFrames.pixel(second, 639 - x, y).max() ?? 0 > 40
                    let c = try SyntheticFrames.pixel(second, x, y).max() ?? 0 > 40
                    lit += a ? 1 : 0
                    flipped += a != b ? 1 : 0
                    same += a != c ? 1 : 0
                }
            }
            #expect(lit > 300)
            #expect(Double(flipped) < Double(lit) * 0.05)
            #expect(Double(same) > Double(lit) * 0.1)
        }
    }

    /// Кадр анимации — функция времени: тот же момент даёт тот же кадр, другой момент — другой.
    @Test func framesFollowClock() async throws {
        let time = Box<TimeInterval>(0)
        let renderer = ReactionRenderer(clock: { time.value })
        try await offPool("конфетти по часам") {
            renderer.trigger(.confetti, at: CGPoint(x: 0.5, y: 0.6))
            time.value = 0.8
            let first = try Self.lit(Self.frame(renderer), Self.all)
            let again = try Self.lit(Self.frame(renderer), Self.all)
            time.value = 1.2
            let later = try Self.lit(Self.frame(renderer), Self.all)
            #expect(first > 50)
            #expect(first == again)
            #expect(first != later)
        }
    }

    /// Без места (кадр вебки) — снизу по центру; цифра счёта гаснет за 1,5 с.
    @Test func numberAtFixedPlace() async throws {
        let time = Box<TimeInterval>(0)
        let renderer = ReactionRenderer(clock: { time.value })
        try await offPool("цифра") {
            renderer.trigger(.number(7), at: nil)
            time.value = 0.5
            let shown = try Self.frame(renderer)
            let bottomCenter = try Self.lit(shown, CGRect(x: 260, y: 220, width: 120, height: 120))
            let topLeft = try Self.lit(shown, CGRect(x: 0, y: 0, width: 200, height: 150))
            #expect(bottomCenter > 50)
            #expect(topLeft == 0)
            time.value = 1.6
            let after = try Self.lit(Self.frame(renderer), Self.all)
            #expect(after == 0)
        }
    }

    /// Бюджет кадра: все реакции сразу на 1280×720 — лучший проход быстрее 4 мс (цель — до 2 мс, локально ~1 мс;
    /// запас на раннер CI).
    @Test func fitsFrameBudget() async throws {
        let time = Box<TimeInterval>(0)
        let renderer = ReactionRenderer(clock: { time.value })
        let best = try await offPool("бюджет реакций") {
            let frame = try SyntheticFrames.bars(width: 1280, height: 720)
            renderer.trigger(.thumbsUp, at: CGPoint(x: 0.3, y: 0.5))
            renderer.trigger(.confetti, at: CGPoint(x: 0.6, y: 0.5))
            renderer.trigger(.hearts, at: CGPoint(x: 0.5, y: 0.6))
            renderer.trigger(.fireworks, at: CGPoint(x: 0.4, y: 0.5))
            renderer.trigger(.number(8), at: nil)
            time.value = 0.6
            // Первые кадры рисуют эмодзи в кеш.
            for _ in 0 ..< 3 {
                _ = renderer.render(frame, sourceSize: Self.source)
            }
            return EffectPerformanceTests.bestMilliseconds(runs: 10) {
                _ = renderer.render(frame, sourceSize: Self.source)
            }
        }
        print("reactions \(best) ms")
        #expect(best < 4, "реакции \(best) мс")
    }

    /// В конвейере реакция поверх эффекта; при «Скоро вернусь» её не видно — только заглушка.
    @Test func pipelineDrawsUnderAway() async throws {
        let time = Box<TimeInterval>(100)
        // Цифра без руки — снизу по центру кадра 1920×1080.
        let spot = CGRect(x: 760, y: 680, width: 400, height: 320)
        try await offPool("конвейер с реакцией") {
            let frame = try SyntheticFrames.make(width: 640, height: 480) { _, _ in (0, 0, 0) }
            let plain = FakeFrameSink()
            let withReaction = FakeFrameSink()
            let reactions = ReactionRenderer(clock: { time.value })
            let pipeline = FramePipeline(sink: withReaction, reactions: reactions) { time.value }
            reactions.trigger(.number(7), at: nil)
            time.value = 100.5
            pipeline.push(VideoFrame(pixelBuffer: frame))
            pipeline.waitUntilIdle()
            let live = try #require(withReaction.lastBuffer)
            let liveReactionLit = try Self.lit(live, spot)
            #expect(liveReactionLit > 100)

            let away = PlaceholderMedia()
            let reference = FramePipeline(sink: plain) { time.value }
            reference.setAway(away)
            pipeline.setAway(away)
            time.value = 101
            reference.push(VideoFrame(pixelBuffer: frame))
            reference.waitUntilIdle()
            pipeline.push(VideoFrame(pixelBuffer: frame))
            pipeline.waitUntilIdle()
            let cardOnly = try #require(plain.lastBuffer)
            let cardWithReaction = try #require(withReaction.lastBuffer)
            let cardOnlyLit = try Self.lit(cardOnly, spot)
            let cardWithReactionLit = try Self.lit(cardWithReaction, spot)
            #expect(cardOnlyLit == cardWithReactionLit)
        }
    }
}
