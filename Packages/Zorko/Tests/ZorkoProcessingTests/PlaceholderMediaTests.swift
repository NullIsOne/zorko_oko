import CoreGraphics
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Своя заглушка: картинка и видео вписываются в выход целиком (поля, без обрезки и растяжения), видео идёт по кругу по подставным часам, битый файл — стандартная
/// карточка с сообщением; в звонок не уходит технический текст.
@Suite(.timeLimit(.minutes(1))) struct PlaceholderMediaTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("placeholder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Картинка: по всем четырём краям зелёная рамка толщиной в десятую часть меньшей стороны (если что-то
    /// обрежется, пропадёт и рамка), внутри — красная слева и синяя справа.
    func image(width: Int, height: Int, name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let border = min(width, height) / 10
        let buffer = try SyntheticFrames.make(width: width, height: height) { x, y in
            if x < border || y < border || x >= width - border || y >= height - border {
                return (0, 255, 0)
            }
            return x < width / 2 ? (255, 0, 0) : (0, 0, 255)
        }
        try SyntheticVideo.writePNG(buffer, to: url)
        return url
    }

    /// Фон полей — как у стандартной карточки.
    func isBackground(_ pixel: [UInt8]) -> Bool {
        let background = PlaceholderImage.background
        return abs(Int(pixel[0]) - Int(background.red)) <= 2 && abs(Int(pixel[1]) - Int(background.green)) <= 2
            && abs(Int(pixel[2]) - Int(background.blue)) <= 2
    }

    /// Где по строке `y` (или столбцу `x`) кончаются поля: первая и последняя точка картинки.
    func extent(_ frame: CVPixelBuffer, row y: Int? = nil, column x: Int? = nil) throws -> ClosedRange<Int> {
        let count = y != nil ? CVPixelBufferGetWidth(frame) : CVPixelBufferGetHeight(frame)
        let inside = try (0..<count).filter { index in
            let pixel = try SyntheticFrames.pixel(frame, y != nil ? index : x ?? 0, y ?? index)
            return !isBackground(pixel)
        }
        let first = try #require(inside.first), last = try #require(inside.last)
        return first...last
    }

    func gray(_ buffer: CVPixelBuffer) throws -> Int {
        Int(try SyntheticFrames.pixel(buffer, CVPixelBufferGetWidth(buffer) / 2, CVPixelBufferGetHeight(buffer) / 2)[1])
    }

    func bytes(_ buffer: CVPixelBuffer?) -> [UInt8] {
        guard let buffer else {
            return []
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return []
        }
        let count = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
        return Array(UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: count))
    }

    /// Широкая (4:1), высокая (1:4) и квадратная картинки вписываются в 16:9 целиком: пропорции сохранены,
    /// зелёная рамка видна со всех сторон (ничего не обрезано), остальное — поля цвета стандартной карточки.
    @Test(arguments: [(1600, 400), (400, 1600), (1000, 1000), (1280, 720)])
    func imageFitsOutput(width: Int, height: Int) throws {
        let url = try image(width: width, height: height, name: "\(width)x\(height).png")
        let media = PlaceholderMedia(source: .image(path: url.path))
        let frame = try #require(media.frame(format: .hd720, now: 0))
        #expect(media.failure == nil)
        #expect(CVPixelBufferGetWidth(frame) == 1280 && CVPixelBufferGetHeight(frame) == 720)

        let columns = try extent(frame, row: 360), rows = try extent(frame, column: 640)
        let shownWidth = Double(columns.count), shownHeight = Double(rows.count)
        let ratio = shownWidth / shownHeight, expected = Double(width) / Double(height)
        #expect(abs(ratio / expected - 1) < 0.01, "пропорции \(ratio), ждали \(expected)")
        // Вписано по большей стороне, по центру.
        #expect(columns.count == 1280 || rows.count == 720)
        #expect(abs((columns.lowerBound + columns.upperBound) - 1279) <= 2)
        #expect(abs((rows.lowerBound + rows.upperBound) - 719) <= 2)

        // Рамка у всех четырёх краёв показанной картинки.
        let edges = [(columns.lowerBound + 1, 360), (columns.upperBound - 1, 360),
                     (640, rows.lowerBound + 1), (640, rows.upperBound - 1)]
        for (x, y) in edges {
            let pixel = try SyntheticFrames.pixel(frame, x, y)
            #expect(pixel[1] > 200 && pixel[0] < 40 && pixel[2] < 40, "(\(x), \(y)): \(pixel), ждали рамку")
        }
        // Внутри — красная и синяя половины.
        let left = try SyntheticFrames.pixel(frame, columns.lowerBound + columns.count / 4, 360)
        let right = try SyntheticFrames.pixel(frame, columns.upperBound - columns.count / 4, 360)
        #expect(left[0] > 200 && left[2] < 40)
        #expect(right[2] > 200 && right[0] < 40)
        if columns.count < 1280 {
            #expect(isBackground(try SyntheticFrames.pixel(frame, 2, 360)))
            #expect(isBackground(try SyntheticFrames.pixel(frame, 1277, 360)))
        }
        if rows.count < 720 {
            #expect(isBackground(try SyntheticFrames.pixel(frame, 640, 2)))
            #expect(isBackground(try SyntheticFrames.pixel(frame, 640, 717)))
        }
    }

    /// Видео 4:3 в 16:9 — тоже вписывание: поля по бокам, кадр по центру во всю высоту.
    @Test func videoFitsOutput() async throws {
        let url = folder.appendingPathComponent("fit.mov")
        try await SyntheticVideo.write(to: url, frames: 2, fps: 10) { _ in 200 }
        // Чтение и разбор кадра — вне общего пула (CVPixelBuffer не Sendable, наружу — только числа).
        let measured = try await offPool("кадр видео") { () -> (Int, Int, Bool, Int)? in
            let media = PlaceholderMedia(source: .video(path: url.path))
            defer { media.stop() }
            guard let frame = media.frame(format: .hd720, now: 0) else {
                return nil
            }
            let columns = try extent(frame, row: 360), rows = try extent(frame, column: 640)
            return (columns.count, rows.count, isBackground(try SyntheticFrames.pixel(frame, 100, 360)),
                    Int(try SyntheticFrames.pixel(frame, 640, 360)[1]))
        }
        let (columns, rows, field, center) = try #require(measured)
        #expect(abs(columns - 960) <= 2)
        #expect(rows == 720)
        #expect(field)
        #expect(abs(center - 200) <= 8)
    }

    /// По умолчанию — нейтральная карточка, а не технический текст: в камеру уходит она.
    @Test func callGetsNeutralCardNotTechnicalText() throws {
        let sink = FakeFrameSink(formats: [.hd720])
        let pipeline = FramePipeline(sink: sink) { 100 }
        pipeline.setPlaceholder(.init(title: "Kinect не подключён", subtitle: "Подключите устройство — картинка вернётся сама"))
        pipeline.tick(now: 101)
        let sent = try #require(sink.lastBuffer)
        let neutral = PlaceholderImage.make(title: PlaceholderMedia.neutralCard.title,
                                            subtitle: PlaceholderMedia.neutralCard.subtitle, format: .hd720)
        let technical = PlaceholderImage.make(title: "Kinect не подключён",
                                              subtitle: "Подключите устройство — картинка вернётся сама", format: .hd720)
        #expect(bytes(sent) == bytes(neutral))
        #expect(bytes(sent) != bytes(technical))
        #expect(pipeline.isShowingPlaceholder)
    }

    /// Своя картинка уходит в камеру вместо карточки; источник вернулся — заглушка пропала.
    @Test func pipelineSendsChosenImage() throws {
        let url = try image(width: 1280, height: 720, name: "own.png")
        let sink = FakeFrameSink(formats: [.hd720])
        let pipeline = FramePipeline(sink: sink) { 100 }
        pipeline.setPlaceholderMedia(PlaceholderMedia(source: .image(path: url.path)))
        pipeline.setPlaceholder(.init(title: "Источник выключен", subtitle: ""))
        pipeline.tick(now: 101)
        let sent = try #require(sink.lastBuffer)
        #expect(try SyntheticFrames.pixel(sent, 200, 360) == [255, 0, 0])
        pipeline.setPlaceholder(nil)
        pipeline.tick(now: 101.2)
        #expect(!pipeline.isShowingPlaceholder)
    }

    /// Видео 6 кадров по 0,1 с (серый 0, 40 … 200) идёт по кругу по подставным часам: после конца снова первый
    /// кадр; после `stop()` начинается сначала.
    @Test func videoLoopsByClock() async throws {
        let url = folder.appendingPathComponent("loop.mov")
        try await SyntheticVideo.write(to: url, frames: 6, fps: 10) { UInt8($0 * 40) }
        let expected: [(TimeInterval, Int)] = [
            (100, 0), (100.05, 0), (100.15, 40), (100.25, 80), (100.55, 200),
            (100.62, 0), (100.75, 40), (101.25, 0), (101.35, 40), (103.45, 160),
        ]
        // Чтение видео — вне общего пула; проверки — после, по снятым уровням (-1 — кадра нет).
        let (animated, levels, restarted, failure) = try await offPool("чтение видео по кругу") {
            let media = PlaceholderMedia(source: .video(path: url.path))
            let level = { (time: TimeInterval) -> Int in
                (try? media.frame(format: .vga, now: time).map { try gray($0) }) ?? -1
            }
            let levels = expected.map { level($0.0) }
            media.stop()
            return (media.isAnimated, levels, level(200), media.failure)
        }
        #expect(animated)
        for ((time, gray), value) in zip(expected, levels) {
            #expect(abs(value - gray) <= 8, "t = \(time): серый \(value), ждали \(gray)")
        }
        #expect(abs(restarted - 0) <= 8)
        #expect(failure == nil)
    }

    /// Видео-заглушка в конвейере: таймер (5 раз в секунду) кадры не шлёт, их шлёт свой таймер с частотой выхода;
    /// 30 проходов за секунду подставных часов — 30 кадров.
    @Test func pipelineSendsVideoAtOutputRate() async throws {
        let url = folder.appendingPathComponent("rate.mov")
        try await SyntheticVideo.write(to: url, frames: 10, fps: 10) { UInt8($0 * 20) }
        let counts = try await offPool("видео-заглушка в конвейере") { () -> [Int] in
            let sink = FakeFrameSink(formats: [.hd720])
            let pipeline = FramePipeline(sink: sink) { 100 }
            pipeline.setPlaceholderMedia(PlaceholderMedia(source: .video(path: url.path)))
            pipeline.setPlaceholder(.init(title: "Источник выключен", subtitle: ""))
            pipeline.tick(now: 101)
            var counts = [sink.sentSizes.count]
            for step in 0 ..< 30 {
                pipeline.placeholderTick(now: 101 + Double(step) / PlaceholderMedia.frameRate)
            }
            counts.append(sink.sentSizes.count)
            pipeline.setPlaceholder(nil)
            pipeline.tick(now: 102.5)
            pipeline.placeholderTick(now: 102.6)
            counts.append(sink.sentSizes.count)
            return counts
        }
        // До таймера кадров нет, 30 проходов — 30 кадров, после возврата источника — ни одного нового.
        #expect(counts == [0, 30, 30])
    }

    /// Битый файл — стандартная карточка и сообщение; проверка до копирования отвечает почему.
    @Test func brokenFileFallsBackToCard() throws {
        let broken = folder.appendingPathComponent("broken.mp4")
        try Data("не видео".utf8).write(to: broken)
        let media = PlaceholderMedia(source: .video(path: broken.path))
        #expect(media.failure != nil)
        #expect(!media.isAnimated)
        let card = PlaceholderImage.make(title: PlaceholderMedia.neutralCard.title,
                                         subtitle: PlaceholderMedia.neutralCard.subtitle, format: .vga)
        #expect(bytes(media.frame(format: .vga, now: 0)) == bytes(card))
        #expect(throws: PlaceholderMedia.ValidationError.unreadable) { try PlaceholderMedia.validate(broken) }
        let brokenImage = folder.appendingPathComponent("broken.png")
        try Data("не картинка".utf8).write(to: brokenImage)
        #expect(PlaceholderMedia(source: .image(path: brokenImage.path)).failure != nil)
        let text = folder.appendingPathComponent("notes.txt")
        try Data("текст".utf8).write(to: text)
        #expect(throws: PlaceholderMedia.ValidationError.unsupported) { try PlaceholderMedia.validate(text) }
    }

    /// Видео больше 100 МБ — подсказка взять поменьше (файл разреженный, места не занимает).
    @Test func tooLargeVideoIsRejected() throws {
        let url = folder.appendingPathComponent("huge.mov")
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(PlaceholderMedia.maxVideoBytes + 1024 * 1024))
        try handle.close()
        #expect(throws: PlaceholderMedia.ValidationError.tooLarge(megabytes: 101)) { try PlaceholderMedia.validate(url) }
    }

    /// Хорошие файлы проходят проверку с правильным типом.
    @Test func validFilesPassValidation() async throws {
        let png = try image(width: 640, height: 360, name: "ok.png")
        #expect(try PlaceholderMedia.validate(png) == .image(path: png.path))
        let video = folder.appendingPathComponent("ok.mov")
        try await SyntheticVideo.write(to: video, frames: 3, fps: 10) { _ in 128 }
        let source = try await offPool("проверка видео") { try PlaceholderMedia.validate(video) }
        #expect(source == .video(path: video.path))
    }
}

/// «Скоро вернусь» в конвейере: плавный переход 0,3 с по подставным часам, заглушка «камеры нет» важнее.
@Suite(.timeLimit(.minutes(1))) struct AwayPipelineTests {
    /// Картинка-заглушка залита серым `level`.
    func media(level: UInt8) throws -> PlaceholderMedia {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString).png")
        try SyntheticVideo.writePNG(try SyntheticFrames.make(width: 320, height: 180) { _, _ in (level, level, level) }, to: url)
        return PlaceholderMedia(source: .image(path: url.path))
    }

    /// Зелёный кадр по центру выхода после смешивания (живой — красно-синий, заглушка — серая 200).
    func centerGreen(_ sink: FakeFrameSink) throws -> Int {
        let buffer = try #require(sink.lastBuffer)
        return Int(try SyntheticFrames.pixel(buffer, CVPixelBufferGetWidth(buffer) / 4, CVPixelBufferGetHeight(buffer) / 2)[1])
    }

    @Test func crossfadesLiveAndAway() throws {
        let time = Box<TimeInterval>(100)
        let sink = FakeFrameSink(formats: [.hd720])
        let pipeline = FramePipeline(sink: sink) { time.value }
        let live = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 1280, height: 720))
        func push(at moment: TimeInterval) throws -> Int {
            time.value = moment
            pipeline.push(live)
            pipeline.waitUntilIdle()
            return try centerGreen(sink)
        }
        #expect(try push(at: 100) == 0)
        pipeline.setAway(try media(level: 200))
        let middle = try push(at: 100.15)
        #expect(middle > 70 && middle < 130, "середина перехода: \(middle)")
        #expect(abs(try push(at: 100.31) - 200) <= 2)
        pipeline.setAway(nil)
        #expect(try push(at: 100.4) > 0)
        #expect(try push(at: 100.62) == 0)
    }

    /// Камеры нет — идёт заглушка «камеры нет», даже если выбран «Скоро вернусь».
    @Test func technicalPlaceholderWins() throws {
        let time = Box<TimeInterval>(100)
        let sink = FakeFrameSink(formats: [.hd720])
        let pipeline = FramePipeline(sink: sink) { time.value }
        pipeline.setPlaceholderMedia(try media(level: 60))
        pipeline.setAway(try media(level: 200))
        pipeline.setPlaceholder(.init(title: "Kinect не подключён", subtitle: ""))
        pipeline.tick(now: 101)
        #expect(abs(try centerGreen(sink) - 60) <= 2)
    }
}
