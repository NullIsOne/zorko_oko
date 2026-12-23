import CoreGraphics
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Рисунок в воздухе. Рисование в кадр — вне общего пула (`offPool`).
@Suite(.serialized, .timeLimit(.minutes(1))) struct AirCanvasTests {
    /// Источник 4:3 и выход 4:3 того же размера: доли кадра совпадают с пикселями без кадрирования.
    static let source = CGSize(width: 640, height: 480)

    static func black() throws -> CVPixelBuffer {
        try SyntheticFrames.make(width: 640, height: 480) { _, _ in (0, 0, 0) }
    }

    static func lit(_ buffer: CVPixelBuffer, _ rect: CGRect) throws -> Int {
        var count = 0
        for y in stride(from: Int(rect.minY), to: Int(rect.maxY), by: 2) {
            for x in stride(from: Int(rect.minX), to: Int(rect.maxX), by: 2) where try SyntheticFrames.pixel(buffer, x, y).max() ?? 0 > 40 {
                count += 1
            }
        }
        return count
    }

    static let all = CGRect(x: 0, y: 0, width: 640, height: 480)

    /// Горизонтальная линия на высоте 0,5 от x 0,1 до 0,4 — 10 точек.
    static func drawLine(_ canvas: AirCanvas, y: Double = 0.5) {
        for index in 0 ..< 10 {
            canvas.add(CGPoint(x: 0.1 + Double(index) * 0.3 / 9, y: y))
        }
    }

    /// Середина светлых пикселей в прямоугольнике.
    static func litCenter(_ buffer: CVPixelBuffer, _ rect: CGRect) throws -> CGPoint? {
        var sumX = 0.0, sumY = 0.0, count = 0.0
        for y in Int(rect.minY) ..< Int(rect.maxY) {
            for x in Int(rect.minX) ..< Int(rect.maxX) where try SyntheticFrames.pixel(buffer, x, y).max() ?? 0 > 40 {
                sumX += Double(x)
                sumY += Double(y)
                count += 1
            }
        }
        return count > 0 ? CGPoint(x: sumX / count, y: sumY / count) : nil
    }

    /// Без рисунка кадр не трогается; линия видна там, где вели палец, и не видна в другой половине кадра.
    @Test func lineWhereFingerWent() async throws {
        let canvas = AirCanvas()
        try await offPool("линия") {
            let cleared = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(cleared, Self.all) == 0)
            Self.drawLine(canvas)
            let frame = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(frame, CGRect(x: 64, y: 230, width: 192, height: 20)) > 150)
            #expect(try Self.lit(frame, CGRect(x: 330, y: 0, width: 310, height: 480)) == 0)
            #expect(try Self.lit(frame, CGRect(x: 0, y: 0, width: 640, height: 200)) == 0)
        }
    }

    /// По умолчанию рисунок не отражён; с отражением для собеседника та же линия — в правой половине кадра.
    @Test func mirroredForViewerMirrors() async throws {
        #expect(!AirCanvas.Style().mirroredForViewer)
        let canvas = AirCanvas()
        canvas.style.mirroredForViewer = true
        try await offPool("отражённая линия") {
            Self.drawLine(canvas)
            let frame = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(frame, CGRect(x: 384, y: 230, width: 192, height: 20)) > 150)
            #expect(try Self.lit(frame, CGRect(x: 0, y: 0, width: 310, height: 480)) == 0)
        }
    }

    /// Перо у кончика пальца при любом кадрировании: курсор стоит в точке источника, переведённой тем же
    /// кадрированием по центру, что и кадр (как точка скелета в превью), а линия кончается ровно в курсоре.
    /// 4:3 → 16:9 режет верх и низ, 16:9 → 4:3 — бока, 720p → 1080p только масштабирует.
    @Test func penSitsOnFingertip() async throws {
        struct Case {
            let source: CGSize
            let width: Int
            let height: Int
            /// Где в выходе (пиксели, начало слева сверху) точка источника (0,75; 0,25).
            let expected: CGPoint
        }
        let cases = [
            Case(source: CGSize(width: 640, height: 480), width: 1280, height: 720, expected: CGPoint(x: 960, y: 120)),
            Case(source: CGSize(width: 1920, height: 1080), width: 640, height: 480, expected: CGPoint(x: 533.3, y: 120)),
            Case(source: CGSize(width: 1280, height: 720), width: 1920, height: 1080, expected: CGPoint(x: 1440, y: 270)),
        ]
        let tip = CGPoint(x: 0.75, y: 0.25)
        try await offPool("перо у пальца") {
            for item in cases {
                let canvas = AirCanvas()
                let around = CGRect(x: item.expected.x - 40, y: item.expected.y - 40, width: 80, height: 80)
                canvas.setCursor(tip, down: true)
                let cursor = canvas.render(try SyntheticFrames.make(width: item.width, height: item.height) { _, _ in (0, 0, 0) },
                                           sourceSize: item.source)
                let center = try #require(try Self.litCenter(cursor, around))
                #expect(abs(center.x - item.expected.x) < 2 && abs(center.y - item.expected.y) < 2, "\(item.source): \(center)")
                // Линия слева к перу: её правый конец — у курсора.
                canvas.setCursor(nil, down: false)
                canvas.add(CGPoint(x: 0.55, y: 0.25))
                canvas.add(tip)
                let line = canvas.render(try SyntheticFrames.make(width: item.width, height: item.height) { _, _ in (0, 0, 0) },
                                         sourceSize: item.source)
                var rightmost = 0
                let row = Int(item.expected.y)
                for x in Int(around.minX) ..< Int(around.maxX) where try SyntheticFrames.pixel(line, x, row).max() ?? 0 > 40 {
                    rightmost = x
                }
                let half = AirCanvas.Style().width * Double(item.height) / 2
                #expect(abs(Double(rightmost) - item.expected.x - half) < 3, "\(item.source): конец \(rightmost)")
            }
        }
    }

    /// Палец идёт слева направо и сверху вниз: на каждом шаге конец линии — в курсоре, линия тянется туда же,
    /// куда шёл палец, и после подъёма пера (линия целиком из кеша) остаётся на месте — без отражения ни по
    /// горизонтали, ни по вертикали. 70 точек — больше куска кеша, чтобы проверить и кешированное начало.
    @Test func strokeFollowsFingerEveryStep() async throws {
        let canvas = AirCanvas()
        try await offPool("линия за пальцем") {
            var first: CGPoint?
            for index in 0 ..< 70 {
                let tip = CGPoint(x: 0.15 + Double(index) * 0.01, y: 0.2 + Double(index) * 0.008)
                canvas.add(tip)
                canvas.setCursor(tip, down: true)
                guard index % 10 == 9 else {
                    continue
                }
                let frame = canvas.render(try Self.black(), sourceSize: Self.source)
                let pixel = CGPoint(x: tip.x * 640, y: tip.y * 480)
                let cursor = try #require(try Self.litCenter(frame, CGRect(x: pixel.x - 12, y: pixel.y - 12, width: 24, height: 24)))
                #expect(abs(cursor.x - pixel.x) < 4 && abs(cursor.y - pixel.y) < 4, "шаг \(index): \(cursor) против \(pixel)")
                // Начало линии — там, где палец был в начале, а не в отражённой точке.
                let start = CGPoint(x: 0.15 * 640, y: 0.2 * 480)
                first = first ?? start
                #expect(try Self.lit(frame, CGRect(x: start.x - 6, y: start.y - 6, width: 12, height: 12)) > 0, "шаг \(index)")
                #expect(try Self.lit(frame, CGRect(x: 640 - start.x - 6, y: start.y - 6, width: 12, height: 12)) == 0)
                #expect(try Self.lit(frame, CGRect(x: start.x - 6, y: 480 - start.y - 6, width: 12, height: 12)) == 0)
            }
            canvas.lift()
            canvas.setCursor(nil, down: false)
            let finished = canvas.render(try Self.black(), sourceSize: Self.source)
            for index in stride(from: 0, to: 70, by: 7) {
                let x = (0.15 + Double(index) * 0.01) * 640, y = (0.2 + Double(index) * 0.008) * 480
                #expect(try Self.lit(finished, CGRect(x: x - 6, y: y - 6, width: 12, height: 12)) > 0, "точка \(index)")
                #expect(try Self.lit(finished, CGRect(x: x - 6, y: 480 - y - 6, width: 12, height: 12)) == 0 || abs(480 - 2 * y) < 30)
            }
        }
    }

    /// Ластик стирает только то, что внутри круга: линия через круг рвётся на две, линия в стороне цела.
    @Test func eraserCutsLineInTwo() async throws {
        let canvas = AirCanvas()
        try await offPool("ластик") {
            Self.drawLine(canvas)
            canvas.lift()
            Self.drawLine(canvas, y: 0.8)
            canvas.lift()
            // Круг в середине верхней линии (x 0,25), радиус 0,05 высоты — 24 px.
            canvas.erase(center: CGPoint(x: 0.25, y: 0.5), radius: 0.05, aspect: 4.0 / 3)
            #expect(canvas.strokeCount == 3)
            let frame = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(frame, CGRect(x: 150, y: 220, width: 20, height: 40)) == 0)
            #expect(try Self.lit(frame, CGRect(x: 70, y: 230, width: 50, height: 20)) > 30)
            #expect(try Self.lit(frame, CGRect(x: 200, y: 230, width: 50, height: 20)) > 30)
            #expect(try Self.lit(frame, CGRect(x: 64, y: 374, width: 192, height: 20)) > 150)
            // Конец линии в круге — линия укорачивается, а не рвётся; круг мимо линий — ничего не меняет.
            canvas.erase(center: CGPoint(x: 0.4, y: 0.8), radius: 0.05, aspect: 4.0 / 3)
            #expect(canvas.strokeCount == 3)
            canvas.erase(center: CGPoint(x: 0.8, y: 0.2), radius: 0.05, aspect: 4.0 / 3)
            #expect(canvas.strokeCount == 3)
            let after = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(after, CGRect(x: 240, y: 374, width: 20, height: 20)) == 0)
            #expect(try Self.lit(after, CGRect(x: 64, y: 374, width: 120, height: 20)) > 80)
            // Ластик целиком накрыл короткий кусок — кусок пропал.
            canvas.erase(center: CGPoint(x: 0.155, y: 0.5), radius: 0.09, aspect: 4.0 / 3)
            #expect(canvas.strokeCount == 2)
        }
    }

    /// Быстрый кулак: круг за шаг перескочил через линию — полоса между прошлым и новым местом стёрта, линия
    /// разорвана; без прошлого места круг стирает только у себя.
    @Test func eraserSweepsBetweenSteps() async throws {
        let swept = AirCanvas(), jumped = AirCanvas()
        for canvas in [swept, jumped] {
            for index in 0 ..< 20 {
                canvas.add(CGPoint(x: 0.5, y: 0.1 + Double(index) * 0.04))
            }
            canvas.lift()
        }
        // Вертикальная линия на x 0,5; кулак прошёл слева направо через неё, круги по 0,03 высоты на x 0,3 и 0,7.
        swept.erase(center: CGPoint(x: 0.3, y: 0.5), radius: 0.03, aspect: 4.0 / 3)
        swept.erase(center: CGPoint(x: 0.7, y: 0.5), radius: 0.03, aspect: 4.0 / 3, from: CGPoint(x: 0.3, y: 0.5))
        #expect(swept.strokeCount == 2)
        jumped.erase(center: CGPoint(x: 0.3, y: 0.5), radius: 0.03, aspect: 4.0 / 3)
        jumped.erase(center: CGPoint(x: 0.7, y: 0.5), radius: 0.03, aspect: 4.0 / 3)
        #expect(jumped.strokeCount == 1)
    }

    /// Круг ластика виден в кадре, пока кулак в зоне.
    @Test func eraserCircleShows() async throws {
        let canvas = AirCanvas()
        try await offPool("круг ластика") {
            canvas.setEraser(CGPoint(x: 0.5, y: 0.5), radius: 0.1, aspect: 4.0 / 3)
            #expect(!canvas.isEmpty)
            let frame = canvas.render(try Self.black(), sourceSize: Self.source)
            // Окружность радиусом 48 px вокруг середины, внутри пусто.
            #expect(try Self.lit(frame, CGRect(x: 360, y: 230, width: 12, height: 20)) > 0)
            #expect(try Self.lit(frame, CGRect(x: 300, y: 220, width: 40, height: 40)) == 0)
            canvas.setEraser(nil, radius: 0, aspect: 1)
            #expect(canvas.isEmpty)
        }
    }

    /// Поднятое перо начинает новую линию; стирание убирает всё.
    @Test func liftAndClear() async throws {
        let canvas = AirCanvas()
        try await offPool("стирание") {
            canvas.add(CGPoint(x: 0.2, y: 0.2))
            canvas.add(CGPoint(x: 0.3, y: 0.2))
            canvas.lift()
            canvas.add(CGPoint(x: 0.2, y: 0.8))
            #expect(canvas.strokeCount == 2)
            canvas.clear()
            #expect(canvas.strokeCount == 0)
            #expect(canvas.isEmpty)
            let cleared = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(cleared, Self.all) == 0)
        }
    }

    /// Курсор виден без рисунка — где пойдёт линия.
    @Test func cursorShowsWherePenIs() async throws {
        let canvas = AirCanvas()
        try await offPool("курсор") {
            canvas.setCursor(CGPoint(x: 0.75, y: 0.25), down: false)
            let frame = canvas.render(try Self.black(), sourceSize: Self.source)
            #expect(try Self.lit(frame, CGRect(x: 460, y: 100, width: 40, height: 40)) > 0)
            #expect(try Self.lit(frame, CGRect(x: 0, y: 200, width: 640, height: 280)) == 0)
            canvas.setCursor(nil, down: false)
            #expect(canvas.isEmpty)
        }
    }

    /// Длинная текущая линия: начало берётся из кеша, хвост рисуется заново — без разрыва и так же, как
    /// та же линия целиком после подъёма пера.
    @Test func cachedStartJoinsLiveTail() async throws {
        let canvas = AirCanvas()
        try await offPool("кеш линии") {
            for index in 0 ..< 70 {
                canvas.add(CGPoint(x: 0.1 + Double(index) * 0.011, y: 0.5 + 0.1 * sin(Double(index) / 6)))
            }
            let active = canvas.render(try Self.black(), sourceSize: Self.source)
            canvas.lift()
            let finished = canvas.render(try Self.black(), sourceSize: Self.source)
            let activeLit = try Self.lit(active, Self.all), finishedLit = try Self.lit(finished, Self.all)
            #expect(activeLit > 500)
            #expect(abs(activeLit - finishedLit) <= finishedLit / 50, "\(activeLit) против \(finishedLit)")
            // По всей длине линии нет пустых столбцов.
            for x in stride(from: 70, to: 500, by: 10) {
                #expect(try Self.lit(active, CGRect(x: x, y: 150, width: 2, height: 180)) > 0, "x \(x)")
            }
        }
    }

    /// Бюджет кадра: исписанный кадр 720p (20 линий по 60 точек) рисуется быстрее 4 мс.
    @Test func fitsFrameBudget() async throws {
        let canvas = AirCanvas()
        let best = try await offPool("бюджет рисунка") {
            let frame = try SyntheticFrames.bars(width: 1280, height: 720)
            for line in 0 ..< 20 {
                for index in 0 ..< 60 {
                    canvas.add(CGPoint(x: 0.1 + Double(index) * 0.013, y: 0.05 + Double(line) * 0.045 + 0.01 * sin(Double(index))))
                }
                canvas.lift()
            }
            return EffectPerformanceTests.bestMilliseconds(runs: 10) {
                _ = canvas.render(frame, sourceSize: Self.source)
            }
        }
        print("air canvas \(best) ms")
        #expect(best < 4, "рисунок \(best) мс")
    }
}
