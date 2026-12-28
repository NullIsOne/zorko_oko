import CoreImage
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoEffectFilters

/// Наборы на настоящем пути кадра — через `EffectProcessor`.
@Suite(.serialized) struct FilterChainRenderTests {
    let processor = EffectProcessor()

    func effect(_ json: String, strength: Double = 1) throws -> LoadedEffect {
        let registry = EffectFormatRegistry([FilterChainFormat()])
        var package = try EffectPackage.open(EffectFile(name: "a.json", data: Data(json.utf8)), registry: registry).package
        if case .format(var reference) = package.effect.content {
            reference.parameters["strength"] = strength
            package.effect.content = .format(reference)
        }
        return try package.load(registry)
    }

    func render(_ effect: LoadedEffect, _ source: CVPixelBuffer, to format: OutputFormat? = nil) throws -> CVPixelBuffer {
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([effect])
        let frame = VideoFrame(pixelBuffer: source)
        if let format {
            return try #require(processor.render(frame, configuration: configuration, to: format))
        }
        return try #require(processor.process(frame, configuration: configuration))
    }

    func expect(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int, _ color: [UInt8], tolerance: Int = 2,
                sourceLocation: SourceLocation = #_sourceLocation) throws {
        let pixel = try SyntheticFrames.pixel(buffer, x, y)
        #expect(zip(pixel, color).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }, "(\(x), \(y)): \(pixel), а не \(color)",
                sourceLocation: sourceLocation)
    }

    /// Порядок фильтров и сила.
    @Test func orderAndStrength() throws {
        let source = try SyntheticFrames.make(width: 64, height: 36) { _, _ in (50, 100, 200) }
        let invert = #"{"filters": [{"filter": "CIColorInvert"}]}"#
        try expect(try render(try effect(invert), source), 32, 18, [205, 155, 55])
        try expect(try render(try effect(invert, strength: 0), source), 32, 18, [50, 100, 200])
        try expect(try render(try effect(invert, strength: 0.5), source), 32, 18, [128, 128, 128])
        let bright = #"{"filter": "CIColorControls", "parameters": {"brightness": 0.2}}"#
        let flip = #"{"filter": "CIColorInvert"}"#
        let gray = try SyntheticFrames.make(width: 64, height: 36) { _, _ in (100, 100, 100) }
        try expect(try render(try effect("{\"filters\": [\(bright), \(flip)]}"), gray), 32, 18, [104, 104, 104], tolerance: 3)
        try expect(try render(try effect("{\"filters\": [\(flip), \(bright)]}"), gray), 32, 18, [206, 206, 206], tolerance: 3)
    }

    /// Размытие не затемняет край кадра.
    @Test func blurKeepsEdges() throws {
        let source = try SyntheticFrames.make(width: 160, height: 90) { _, _ in (200, 200, 200) }
        let out = try render(try effect(#"{"filters": [{"filter": "CIGaussianBlur", "parameters": {"radius": 100}}]}"#), source)
        for (x, y) in [(0, 0), (159, 0), (0, 89), (159, 89)] {
            try expect(out, x, y, [200, 200, 200])
        }
    }

    /// Длина задана для кадра высотой 1080: клетка пикселизации занимает одну долю кадра при любом разрешении.
    @Test(arguments: [180, 360])
    func lengthsFollowFrameSize(height: Int) throws {
        let width = height * 16 / 9
        let source = try SyntheticFrames.make(width: width, height: height) { x, _ in
            let value = UInt8(x * 255 / (width - 1))
            return (value, value, value)
        }
        let out = try render(try effect(#"{"filters": [{"filter": "CIPixellate", "parameters": {"scale": 120}}]}"#), source)
        let row = try (0 ..< width).map { try SyntheticFrames.pixel(out, $0, height / 2)[0] }
        // 120 из 1080 — 16 клеток на ширину 1920; центр кадра может дать ещё одну неполную.
        #expect((15 ... 18).contains(Set(row).count), "\(Set(row).count)")
    }

    /// Каждый разрешённый фильтр на крайних значениях даёт непрозрачный кадр того же размера.
    @Test func everyFilterRenders() throws {
        let width = 160, height = 120
        let source = try SyntheticFrames.bars(width: width, height: height)
        for kind in FilterKind.all.values.sorted(by: { $0.name < $1.name }) {
            for edge in 0 ..< 3 {
                var values: [String: Any] = [:]
                for parameter in kind.parameters where edge > 0 {
                    switch parameter.kind {
                    case .number(let range), .length(let range, _), .angle(let range):
                        values[parameter.name] = edge == 1 ? range.lowerBound : range.upperBound
                    case .point: values[parameter.name] = edge == 1 ? [0, 0] : [1, 1]
                    case .color: values[parameter.name] = edge == 1 ? [0, 0, 0] : [1, 1, 1]
                    }
                }
                let object = ["filters": [["filter": kind.name, "parameters": values]]]
                let json = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
                let out = try render(try effect(json), source)
                #expect(CVPixelBufferGetWidth(out) == width)
                CVPixelBufferLockBaseAddress(out, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
                let base = try #require(CVPixelBufferGetBaseAddress(out))
                let row = CVPixelBufferGetBytesPerRow(out)
                let alphas = stride(from: 0, to: height, by: 7).flatMap { y in
                    stride(from: 0, to: width, by: 7).map { base.load(fromByteOffset: y * row + $0 * 4 + 3, as: UInt8.self) }
                }
                #expect(alphas.allSatisfy { $0 > 250 }, "\(kind.name), \(edge)")
            }
        }
    }

    /// Примеры укладываются в бюджет кадра (лучший проход: чужая нагрузка только прибавляет).
    @Test func samplesFitBudget() throws {
        let source = try SyntheticFrames.bars(width: 1280, height: 720)
        for sample in FilterChainSample.allCases {
            let effect = try effect(sample.json)
            var best = Double.infinity
            for _ in 0 ..< 8 {
                let started = ProcessInfo.processInfo.systemUptime
                _ = try render(effect, source, to: .hd1080)
                best = min(best, (ProcessInfo.processInfo.systemUptime - started) * 1000)
            }
            print(String(format: "Набор «%@»: %.1f мс", sample.title, best))
            #expect(best < 33, "\(sample.title): \(best) мс")
        }
    }
}
