import CoreGraphics
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoEffectImage

/// Картинки на настоящем пути кадра — через `EffectProcessor`.
@Suite(.serialized) struct PictureRenderTests {
    static let gray: [UInt8] = [100, 100, 100]

    let processor = EffectProcessor()

    func effect(_ format: any EffectFormat, _ picture: Data, area: CustomEffect.Area? = nil,
                _ parameters: [String: Double] = [:]) throws -> LoadedEffect {
        let registry = EffectFormatRegistry([format])
        var package = try EffectPackage.open(EffectFile(name: "a.png", data: picture), registry: registry).package
        package.effect.area = area ?? package.effect.area
        if case .format(var reference) = package.effect.content {
            reference.parameters = parameters
            package.effect.content = .format(reference)
        }
        return try package.load(registry)
    }

    /// Серый кадр; маска: левая половина — человек.
    func frame(width: Int, height: Int) throws -> VideoFrame {
        var mask = Mask8(width: width, height: height)
        for y in 0 ..< height {
            for x in 0 ..< width / 2 {
                mask.bytes[y * width + x] = 255
            }
        }
        return VideoFrame(pixelBuffer: try SyntheticFrames.make(width: width, height: height) { _, _ in (100, 100, 100) },
                          personMask: mask.pixelBuffer())
    }

    /// Серый кадр с эффектом. `format` — выход с кадрированием, nil — кадр как есть.
    func render(_ effect: LoadedEffect, width: Int = 320, height: Int = 180, to format: OutputFormat? = nil) throws -> CVPixelBuffer {
        let frame = try frame(width: width, height: height)
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([effect])
        if let format {
            return try #require(processor.render(frame, configuration: configuration, to: format))
        }
        return try #require(processor.process(frame, configuration: configuration))
    }

    /// Точка кадра, y сверху.
    func expect(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int, _ color: [UInt8], tolerance: Int = 2,
                sourceLocation: SourceLocation = #_sourceLocation) throws {
        let pixel = try SyntheticFrames.pixel(buffer, x, y)
        #expect(zip(pixel, color).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }, "(\(x), \(y)): \(pixel), а не \(color)",
                sourceLocation: sourceLocation)
    }

    /// Логотип в правом верхнем углу: ровные края, верная сторона и цвет как в файле.
    @Test func overlayInCorner() throws {
        let logo = try makePicture(200, 200, fill(1, 0.5, 0))
        let out = try render(try effect(OverlayFormat(), logo, ["scale": 0.5, "x": 1, "y": 1]))
        // 90×90 точек: x 230…319, y 0…89 сверху.
        for (x, y) in [(230, 0), (319, 0), (230, 89), (319, 89), (275, 45)] {
            try expect(out, x, y, [255, 128, 0])
        }
        for (x, y) in [(229, 45), (275, 90), (0, 0), (319, 179)] {
            try expect(out, x, y, Self.gray)
        }
    }

    /// Kinect 4:3: верх и низ кадра обрежутся до 16:9, а логотип обязан остаться целым.
    @Test func overlayStaysInsideCroppedFrame() throws {
        let logo = try makePicture(200, 200, fill(1, 1, 1))
        for (y, row) in [(1.0, 20), (0.0, 700)] {
            let out = try render(try effect(OverlayFormat(), logo, ["scale": 0.25, "x": 0, "y": y]), width: 640, height: 480, to: .hd720)
            try expect(out, 20, row, [255, 255, 255])
            try expect(out, 160, row, [255, 255, 255])
            try expect(out, 200, row, Self.gray)
            try expect(out, 20, y > 0 ? 200 : 520, Self.gray)
        }
    }

    /// Полупрозрачное и ползунок непрозрачности.
    @Test func overlayOpacity() throws {
        let white = try makePicture(64, 36, fill(1, 1, 1)), half = try makePicture(64, 36, fill(1, 1, 1, 0.5))
        try expect(try render(try effect(OverlayFormat(), white, ["opacity": 0.5])), 160, 90, [178, 178, 178])
        try expect(try render(try effect(OverlayFormat(), half)), 160, 90, [178, 178, 178])
        try expect(try render(try effect(OverlayFormat(), half, ["opacity": 0.5])), 160, 90, [139, 139, 139])
        try expect(try render(try effect(OverlayFormat(), white, ["opacity": 0])), 160, 90, Self.gray)
    }

    /// Рамка растягивается под кадр других пропорций и не закрывает середину.
    @Test func frameSampleKeepsCenter() throws {
        let registry = EffectFormatRegistry([OverlayFormat()])
        let sample = try #require(registry.samples.first)
        let loaded = try EffectPackage.open(sample.makeFile(), registry: registry, as: sample.format).loaded
        let out = try render(loaded, width: 640, height: 480, to: .hd720)
        try expect(out, 640, 360, Self.gray)
        for (x, y) in [(4, 360), (1275, 360), (640, 4), (640, 715)] {
            #expect(try SyntheticFrames.pixel(out, x, y)[0] > 230)
        }
    }

    /// Трафарет: по прозрачности, по яркости и наоборот.
    @Test func stencil() throws {
        let circle = try makePicture(180, 180) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fillEllipse(in: CGRect(x: 20, y: 20, width: 140, height: 140))
        }
        let byAlpha = try render(try effect(StencilFormat(), circle))
        try expect(byAlpha, 160, 90, Self.gray)
        try expect(byAlpha, 160, 5, [0, 0, 0])
        try expect(byAlpha, 5, 90, [0, 0, 0])
        let inverted = try render(try effect(StencilFormat(), circle, ["inverted": 1, "outside": 1]))
        try expect(inverted, 160, 90, [255, 255, 255])
        try expect(inverted, 5, 90, Self.gray)

        let bright = try makePicture(320, 180) { context in
            fill(0, 0, 0)(context)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 180))
        }
        let byBrightness = try render(try effect(StencilFormat(), bright))
        try expect(byBrightness, 80, 90, Self.gray)
        try expect(byBrightness, 240, 90, [0, 0, 0])
        // Размытый одноцветный кадр — тот же цвет, без тёмных краёв.
        let blurred = try render(try effect(StencilFormat(), bright, ["outside": 2]))
        try expect(blurred, 319, 0, Self.gray)
    }

    /// Плитка повторяется без швов и ложится только на фон.
    @Test func tiledBackground() throws {
        // Верх плитки красный, низ синий.
        let tile = try makePicture(64, 64) { context in
            fill(0, 0, 1)(context)
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
        }
        let out = try render(try effect(TextureFormat(), tile, ["mode": 2, "tile": 1.0 / 3]))
        // Плитка 60 точек; человек слева не тронут.
        try expect(out, 40, 90, Self.gray)
        for x in stride(from: 200, to: 320, by: 1) {
            for (y, color) in [(10, [255, 0, 0]), (50, [0, 0, 255]), (70, [255, 0, 0]), (130, [255, 0, 0])] as [(Int, [UInt8])] {
                try expect(out, x, y, color)
            }
        }
    }

    @Test func textureFillsAnyProportions() throws {
        let picture = try makePicture(300, 700, fill(0, 1, 0))
        for mode in [0.0, 1.0] {
            let out = try render(try effect(TextureFormat(), picture, area: .frame, ["mode": mode]))
            for (x, y) in [(0, 0), (319, 0), (0, 179), (319, 179), (160, 90)] {
                try expect(out, x, y, [0, 255, 0])
            }
        }
    }

    /// Самая большая картинка укладывается в бюджет кадра (лучший проход: чужая нагрузка только прибавляет).
    @Test func largestPictureFitsBudget() throws {
        let data = try makePicture(4096, 4096, fill(1, 0, 0, 0.5))
        let frame = try frame(width: 640, height: 480)
        for format in [OverlayFormat(), StencilFormat(), TextureFormat()] as [any EffectFormat] {
            var configuration = EffectsConfiguration()
            configuration.customEffects = CustomEffectChain([try effect(format, data)])
            var best = Double.infinity
            for _ in 0 ..< 8 {
                let started = ProcessInfo.processInfo.systemUptime
                _ = processor.render(frame, configuration: configuration, to: .hd1080)
                best = min(best, (ProcessInfo.processInfo.systemUptime - started) * 1000)
            }
            print(String(format: "Картинка 4096×4096, %@: %.1f мс", format.title, best))
            #expect(best < 33, "\(format.title): \(best) мс")
        }
    }
}
