import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoEffectLUT

/// LUT на настоящем пути кадра — через `EffectProcessor`.
@Suite(.serialized) struct LUTRenderTests {
    let processor = EffectProcessor()

    func effect(_ text: String, area: CustomEffect.Area = .frame, strength: Double = 1) throws -> LoadedEffect {
        let registry = EffectFormatRegistry([LUTFormat()])
        var package = try EffectPackage.open(EffectFile(name: "a.cube", data: Data(text.utf8)), registry: registry).package
        package.effect.area = area
        if case .format(var reference) = package.effect.content {
            reference.parameters["strength"] = strength
            package.effect.content = .format(reference)
        }
        return try package.load(registry)
    }

    func render(_ effect: LoadedEffect, _ frame: VideoFrame) throws -> CVPixelBuffer {
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([effect])
        return try #require(processor.process(frame, configuration: configuration))
    }

    /// Все уровни серого и цвета: кадр 256×16.
    func gradient() throws -> CVPixelBuffer {
        try SyntheticFrames.make(width: 256, height: 16) { x, y in
            y < 8 ? (UInt8(x), UInt8(x), UInt8(x)) : (UInt8(x), UInt8(255 - x), 128)
        }
    }

    func expectEqual(_ a: [UInt8], _ b: [UInt8], tolerance: Int, _ comment: String) {
        #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }, "\(comment): \(a) и \(b)")
    }

    /// LUT-тождество не меняет кадр.
    @Test(arguments: [17, 33, 65])
    func identityKeepsFrame(size: Int) throws {
        let source = try gradient()
        let out = try render(try effect(cubeText(size)), VideoFrame(pixelBuffer: source))
        for x in 0 ..< 256 {
            for y in [2, 12] {
                expectEqual(try SyntheticFrames.pixel(out, x, y), try SyntheticFrames.pixel(source, x, y), tolerance: 1, "x \(x)")
            }
        }
    }

    /// Таблица применяется к значениям кадра как есть: без перевода в линейный свет и обратно.
    @Test func appliesToEncodedValues() throws {
        let out = try render(try effect(cubeText(33) { (1 - $0, $1 * 0.5, $2) }), VideoFrame(pixelBuffer: try gradient()))
        for x in stride(from: 0, to: 256, by: 15) {
            expectEqual(try SyntheticFrames.pixel(out, x, 2), [UInt8(255 - x), UInt8((Double(x) / 2).rounded()), UInt8(x)],
                        tolerance: 2, "x \(x)")
        }
    }

    @Test func strengthIsLinear() throws {
        let source = try gradient()
        let half = try render(try effect(cubeText(17) { _, _, _ in (1, 1, 1) }, strength: 0.5), VideoFrame(pixelBuffer: source))
        expectEqual(try SyntheticFrames.pixel(half, 100, 2), [178, 178, 178], tolerance: 2, "половина")
        let none = try render(try effect(cubeText(17) { _, _, _ in (1, 1, 1) }, strength: 0), VideoFrame(pixelBuffer: source))
        expectEqual(try SyntheticFrames.pixel(none, 100, 2), [100, 100, 100], tolerance: 1, "ноль")
    }

    /// Область по маске: человек слева меняется, фон — нет, и наоборот.
    @Test func areaFollowsMask() throws {
        let source = try SyntheticFrames.make(width: 64, height: 48) { _, _ in (100, 100, 100) }
        var mask = Mask8(width: 64, height: 48)
        for y in 0 ..< 48 {
            for x in 0 ..< 32 {
                mask.bytes[y * 64 + x] = 255
            }
        }
        let frame = VideoFrame(pixelBuffer: source, personMask: mask.pixelBuffer())
        let white = cubeText(17) { _, _, _ in (1, 1, 1) }
        let person = try render(try effect(white, area: .person), frame)
        expectEqual(try SyntheticFrames.pixel(person, 8, 24), [255, 255, 255], tolerance: 1, "человек")
        expectEqual(try SyntheticFrames.pixel(person, 56, 24), [100, 100, 100], tolerance: 1, "фон")
        let background = try render(try effect(white, area: .background), frame)
        expectEqual(try SyntheticFrames.pixel(background, 8, 24), [100, 100, 100], tolerance: 1, "человек")
        expectEqual(try SyntheticFrames.pixel(background, 56, 24), [255, 255, 255], tolerance: 1, "фон")
    }

    /// Самый большой куб укладывается в бюджет кадра с запасом (лучший проход: чужая нагрузка только прибавляет).
    @Test func largestCubeFitsBudget() throws {
        let effect = try effect(cubeText(65))
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480))
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([effect])
        var best = Double.infinity
        for _ in 0 ..< 12 {
            let started = ProcessInfo.processInfo.systemUptime
            _ = processor.process(frame, configuration: configuration)
            best = min(best, (ProcessInfo.processInfo.systemUptime - started) * 1000)
        }
        #expect(best < 25, "LUT 65³: \(best) мс")
    }
}
