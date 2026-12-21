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

    /// Центр головы по глубине: верх силуэта и середина по ширине в полосе под ним.
    @Test func headCenterFromDepth() throws {
        let center = try #require(HologramRenderer.headCenter(syntheticDepth(), farMillimeters: 1200))
        #expect(abs(center.x - 30) < 2 && abs(center.y - 11) < 2)
        #expect(HologramRenderer.headCenter(syntheticDepth(person: 3000), farMillimeters: 1200) == nil)
    }

    func litPixels(_ buffer: CVPixelBuffer, where include: (Int, Int) -> Bool = { _, _ in true }) throws -> [[UInt8]] {
        var pixels: [[UInt8]] = []
        for y in 0 ..< CVPixelBufferGetHeight(buffer) {
            for x in 0 ..< CVPixelBufferGetWidth(buffer) where include(x, y) {
                pixels.append(try SyntheticFrames.pixel(buffer, x, y))
            }
        }
        return pixels
    }

    /// В такт речи строки колышутся волной от рта; без речи кадр тот же, что раньше.
    @Test func speechWavesLines() throws {
        let renderer = try #require(HologramRenderer())
        let depth = syntheticDepth()
        let mouth = CGPoint(x: 0.5, y: 0.7)
        let silent = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines, mouth: mouth, time: 1))
        let silentPixels = try litPixels(silent)
        let plain = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines, time: 1))
        #expect(try litPixels(plain) == silentPixels)
        let speaking = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines,
                                                    speech: SpeechPulse(pulse: 1, flash: 0, tone: 0.5), mouth: mouth,
                                                    time: 1.1))
        let speakingPixels = try litPixels(speaking)
        let changed = zip(speakingPixels, silentPixels).filter { $0 != $1 }.count
        #expect(changed > 60, "изменилось пикселей: \(changed)")
        // Гребень волны ярче любой строки без речи (у голубого растёт красный канал).
        let silentMax = silentPixels.map { $0[2] }.max() ?? 0
        #expect((speakingPixels.map { $0[2] }.max() ?? 0) > silentMax + 30)
    }

    /// На пике речи точки разлетаются: появляются за пределами силуэта.
    @Test func speechScattersPoints() throws {
        let renderer = try #require(HologramRenderer())
        let outside: (Int, Int) -> Bool = { x, y in x < 14 || x > 49 || y < 6 }
        let silent = try #require(renderer.render(depth: syntheticDepth(), farMillimeters: 1200, style: .points, time: 1))
        #expect(try litPixels(silent, where: outside).allSatisfy { $0 == [0, 0, 0] })
        let peak = try #require(renderer.render(depth: syntheticDepth(), farMillimeters: 1200, style: .points,
                                                speech: SpeechPulse(pulse: 1, flash: 1, tone: 0.5), time: 1))
        #expect(try litPixels(peak, where: outside).contains { $0 != [0, 0, 0] })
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
