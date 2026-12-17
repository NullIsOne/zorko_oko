import Foundation
import CoreVideo
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

func privacyConfiguration(_ privacy: EffectSettings.Privacy, depth: Bool = false) -> EffectsConfiguration {
    var settings = EffectSettings()
    settings.privacy = privacy
    return EffectsConfiguration(settings: settings, sourceHasDepth: depth)
}

@Suite struct PrivacyTests {
    @Test func requirements() {
        #expect(privacyConfiguration(.silhouette).requirements == [.personMask])
        #expect(privacyConfiguration(.stylized, depth: true).requirements == [.depth, .personMask])
        #expect(privacyConfiguration(.hologram, depth: true).requirements == [.depth])
        // Голограмма без глубины недоступна: ничего не включаем.
        #expect(privacyConfiguration(.hologram).requirements.isEmpty)
        #expect(!privacyConfiguration(.hologram).isActive)
    }

    /// Силуэт: человек залит цветом, по краю светлый контур, фон как был.
    @Test func silhouetteFillsPersonAndKeepsBackground() throws {
        let source = try checkerFrame()
        var config = privacyConfiguration(.silhouette)
        config.settings.silhouetteColor = .init(red: 0, green: 0, blue: 1)
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: source, personMask: personMask()),
                                                         configuration: config))
        #expect(try SyntheticFrames.pixel(out, 31, 29) == [0, 0, 255])
        #expect(try SyntheticFrames.pixel(out, 3, 3) == SyntheticFrames.pixel(source, 3, 3))
        // Край маски (x = 16) — контур светлее заливки.
        let edge = try SyntheticFrames.pixel(out, 16, 30)
        #expect(edge[0] > 150 && edge[1] > 150)
    }

    /// Стилизация меняет человека, фон остаётся.
    @Test func stylizedChangesPersonOnly() throws {
        let source = try SyntheticFrames.make(width: 64, height: 48) { x, y in
            (UInt8(x * 4), UInt8(y * 5), 90)
        }
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: source, personMask: personMask()),
                                                         configuration: privacyConfiguration(.stylized)))
        var changed = 0
        for x in 24 ..< 40 {
            if try SyntheticFrames.pixel(out, x, 30) != SyntheticFrames.pixel(source, x, 30) {
                changed += 1
            }
        }
        #expect(changed > 8)
        #expect(try SyntheticFrames.pixel(out, 3, 3) == SyntheticFrames.pixel(source, 3, 3))
    }

    @Test func settingsDecodeWithoutPrivacyFields() throws {
        let settings = try JSONDecoder().decode(EffectSettings.self, from: Data(#"{"background":"remove"}"#.utf8))
        #expect(settings.privacy == .off)
        #expect(settings.hologramStyle == .lines)
        #expect(!settings.nightMode)
        #expect(settings.irBrightness == nil)
    }
}

@Suite struct HologramTests {
    /// Человек ближе границы нарисован строками, фон дальше границы и дыры — чёрные.
    @Test func linesForNearBlackForFar() throws {
        let renderer = try #require(HologramRenderer())
        let depth = syntheticDepth(person: 800, background: 3000) { mm in
            mm[30 * 64 + 40] = DepthFrame.noValue
        }
        let out = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines))
        #expect(CVPixelBufferGetWidth(out) == 64)
        // Строка 30 делится на 3 — яркая; внутри силуэта, далеко от края.
        let line = try SyntheticFrames.pixel(out, 30, 30)
        #expect(line[1] > 120 && line[2] > 120)
        let between = try SyntheticFrames.pixel(out, 30, 31)
        #expect(Int(between[2]) < Int(line[2]))
        #expect(try SyntheticFrames.pixel(out, 4, 4) == [0, 0, 0])
        #expect(try SyntheticFrames.pixel(out, 40, 30) == [0, 0, 0])
    }

    @Test func pointsStyleLeavesGaps() throws {
        let renderer = try #require(HologramRenderer())
        let out = try #require(renderer.render(depth: syntheticDepth(), farMillimeters: 1200, style: .points))
        #expect(try SyntheticFrames.pixel(out, 32, 32)[2] > 100)
        #expect(try SyntheticFrames.pixel(out, 34, 34) == [0, 0, 0])
    }

    /// Через процессор голограмма заменяет весь кадр; глубины ещё нет — чёрный кадр, не живое видео.
    @Test func hologramReplacesFrame() throws {
        let processor = EffectProcessor()
        let config = privacyConfiguration(.hologram, depth: true)
        let source = try checkerFrame()
        let out = try #require(processor.process(VideoFrame(pixelBuffer: source, depth: syntheticDepth()),
                                                 configuration: config))
        #expect(try SyntheticFrames.pixel(out, 2, 2)[2] < 40)
        let empty = try #require(processor.process(VideoFrame(pixelBuffer: source), configuration: config))
        #expect(try SyntheticFrames.pixel(empty, 31, 29) == [0, 0, 0])
    }
}
