import CoreVideo
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Кадр 64×48 в клетку 1×1 (чёрный и белый): размытие её сразу превращает в серый.
func checkerFrame() throws -> CVPixelBuffer {
    try SyntheticFrames.make(width: 64, height: 48) { x, y in
        (x + y) % 2 == 0 ? (255, 255, 255) : (0, 0, 0)
    }
}

/// Маска 64×48: человек — прямоугольник x 16..<48, y 8..<48.
func personMask() -> CVPixelBuffer? {
    var mask = Mask8(width: 64, height: 48)
    for y in 8 ..< 48 {
        for x in 16 ..< 48 {
            mask.bytes[y * 64 + x] = 255
        }
    }
    return mask.pixelBuffer()
}

func configuration(_ background: EffectSettings.Background, depth: Bool = false) -> EffectsConfiguration {
    var settings = EffectSettings()
    settings.background = background
    return EffectsConfiguration(settings: settings, sourceHasDepth: depth)
}

@Suite struct EffectProcessorTests {
    let processor = EffectProcessor()

    @Test func offPassesFrameThrough() throws {
        let frame = VideoFrame(pixelBuffer: try checkerFrame())
        #expect(processor.process(frame, configuration: configuration(.off)) == nil)
    }

    /// Размытие фона не трогает пиксели человека.
    @Test func blurKeepsPersonPixels() throws {
        let source = try checkerFrame()
        let frame = VideoFrame(pixelBuffer: source, personMask: personMask())
        let out = try #require(processor.process(frame, configuration: configuration(.blur)))
        // Глубоко внутри человека — исходная клетка.
        for (x, y) in [(30, 28), (31, 28), (32, 30)] {
            let expected = try SyntheticFrames.pixel(source, x, y)
            let actual = try SyntheticFrames.pixel(out, x, y)
            #expect(zip(expected, actual).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        }
        // Фон размыт до серого.
        let background = try SyntheticFrames.pixel(out, 4, 4)
        #expect(background.allSatisfy { $0 > 60 && $0 < 200 })
    }

    /// Удаление: фон — выбранный цвет, человек — как был.
    @Test func removeUsesColorByMask() throws {
        let source = try checkerFrame()
        let frame = VideoFrame(pixelBuffer: source, personMask: personMask())
        var config = configuration(.remove)
        config.settings.removeColor = .init(red: 0, green: 1, blue: 0)
        let out = try #require(processor.process(frame, configuration: config))
        #expect(try SyntheticFrames.pixel(out, 2, 2) == [0, 255, 0])
        #expect(try SyntheticFrames.pixel(out, 31, 29) == SyntheticFrames.pixel(source, 31, 29))
    }

    /// Замена берёт фон из картинки по маске: вверху кадра — верхний цвет градиента «Сумерки».
    @Test func replaceTakesBackgroundByMask() throws {
        let source = try checkerFrame()
        let frame = VideoFrame(pixelBuffer: source, personMask: personMask())
        let out = try #require(processor.process(frame, configuration: configuration(.replace)))
        let top = try SyntheticFrames.pixel(out, 2, 0)
        #expect(abs(Int(top[0]) - 41) <= 6 && abs(Int(top[1]) - 31) <= 6 && abs(Int(top[2]) - 82) <= 6)
        #expect(try SyntheticFrames.pixel(out, 31, 29) == SyntheticFrames.pixel(source, 31, 29))
    }

    /// Маски ещё нет — весь кадр считается фоном, ничего не «просвечивает».
    @Test func missingMaskHidesEverything() throws {
        let frame = VideoFrame(pixelBuffer: try checkerFrame())
        var config = configuration(.remove)
        config.settings.removeColor = .init(red: 1, green: 0, blue: 0)
        let out = try #require(processor.process(frame, configuration: config))
        #expect(try SyntheticFrames.pixel(out, 31, 29) == [255, 0, 0])
    }

    /// Kinect: маска по глубине, человек за порогом и рамка без данных — фон.
    @Test func kinectDepthMask() throws {
        let frame = VideoFrame(pixelBuffer: try checkerFrame(), depth: syntheticDepth())
        let mask = try #require(processor.depthPersonMask(for: frame, configuration: configuration(.blur, depth: true)))
        #expect(mask[32, 30] == 255)
        #expect(mask[4, 4] == 0)
    }

    @Test func kinectWithoutDepthYetHasNoMask() throws {
        let frame = VideoFrame(pixelBuffer: try checkerFrame())
        #expect(processor.depthPersonMask(for: frame, configuration: configuration(.blur, depth: true)) == nil)
    }
}

@Suite struct AsyncMaskTests {
    /// В приложении кадр не ждёт маску: первый кадр (маски ещё нет) прячет всё, следующий берёт готовую.
    @Test func frameUsesLatestReadyMask() throws {
        let processor = EffectProcessor(asyncMask: true)
        var config = configuration(.remove, depth: true)
        config.settings.removeColor = .init(red: 1, green: 0, blue: 0)
        config.isInfrared = true
        let source = try checkerFrame()
        let frame = VideoFrame(pixelBuffer: source, depth: syntheticDepth())
        let first = try #require(processor.process(frame, configuration: config))
        #expect(try SyntheticFrames.pixel(first, 31, 29) == [255, 0, 0])
        processor.waitForMask()
        let second = try #require(processor.process(frame, configuration: config))
        #expect(try SyntheticFrames.pixel(second, 31, 29) == SyntheticFrames.pixel(source, 31, 29))
        #expect(processor.takeMaskTimings().masks >= 1)
    }
}

@Suite struct GPUOutputTests {
    /// Растяжение до выхода на GPU даёт то же, что `FrameRenderer`: 4:3 → 16:9 срезает полосы сверху и снизу.
    @Test func cropsAndScalesLikeFrameRenderer() throws {
        let source = try SyntheticFrames.bars(width: 640, height: 480, border: 60)
        let out = try #require(EffectProcessor().render(VideoFrame(pixelBuffer: source),
                                                        configuration: EffectsConfiguration(), to: .hd720))
        #expect(CVPixelBufferGetWidth(out) == 1280)
        #expect(CVPixelBufferGetHeight(out) == 720)
        let top = try SyntheticFrames.pixel(out, 100, 4)
        let bottom = try SyntheticFrames.pixel(out, 1200, 715)
        #expect(top[1] < 40 && top[0] > 200)
        #expect(bottom[1] < 40 && bottom[2] > 200)
    }

    /// С эффектом результат сразу в формате выхода.
    @Test func effectRenderedAtOutputSize() throws {
        let frame = VideoFrame(pixelBuffer: try checkerFrame(), personMask: personMask())
        let out = try #require(EffectProcessor().render(frame, configuration: configuration(.blur), to: .hd1080))
        #expect(CVPixelBufferGetWidth(out) == 1920)
        #expect(CVPixelBufferGetHeight(out) == 1080)
    }
}

@Suite struct MaskRateTests {
    /// Маска глубины считается не чаще `maskInterval`: между расчётами кадр берёт последнюю готовую.
    @Test func depthMaskRateLimited() throws {
        let processor = EffectProcessor(asyncMask: true, maskInterval: 10)
        let frame = VideoFrame(pixelBuffer: try checkerFrame(), depth: syntheticDepth())
        let config = configuration(.blur, depth: true)
        for _ in 0 ..< 6 {
            _ = processor.process(frame, configuration: config)
            processor.waitForMask()
        }
        #expect(processor.takeMaskTimings().masks == 1)
    }

    /// По умолчанию — 15 масок в секунду.
    @Test func defaultIsFifteenPerSecond() {
        #expect(abs(EffectProcessor.defaultMaskInterval - 1.0 / 15) < 0.0001)
    }
}
