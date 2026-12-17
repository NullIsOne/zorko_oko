import Accelerate
import CoreVideo
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

func nightConfiguration(tint: EffectSettings.NightTint = .gray) -> EffectsConfiguration {
    var settings = EffectSettings()
    settings.nightMode = true
    settings.nightTint = tint
    return EffectsConfiguration(settings: settings, sourceHasDepth: true, isInfrared: true)
}

@Suite struct NightEffectTests {
    @Test func percentilesSkipOutliers() {
        var histogram = [vImagePixelCount](repeating: 0, count: 256)
        for value in 20 ... 60 {
            histogram[value] = 100
        }
        histogram[255] = 5
        let levels = NightLevels.percentiles(histogram)
        #expect(abs(levels.low - 20) <= 1)
        #expect(abs(levels.high - 60) <= 1)
    }

    /// Ровная картинка: разброс не меньше минимального, шум не растягивается на весь диапазон.
    @Test func flatImageKeepsMinimumSpread() {
        var histogram = [vImagePixelCount](repeating: 0, count: 256)
        histogram[100] = 1000
        let levels = NightLevels.percentiles(histogram)
        #expect(levels.high - levels.low >= NightLevels.minimumSpread)
    }

    /// Тусклый ИК-кадр (20…60) после ночной обработки растянут почти на весь диапазон.
    @Test func levelsStretched() throws {
        let frame = try SyntheticFrames.make(width: 64, height: 48) { x, _ in
            let value = UInt8(20 + x * 40 / 63)
            return (value, value, value)
        }
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: frame),
                                                         configuration: nightConfiguration()))
        let dark = try SyntheticFrames.pixel(out, 3, 24)
        let bright = try SyntheticFrames.pixel(out, 60, 24)
        #expect(dark[0] < 40)
        #expect(bright[0] > 215)
    }

    /// Точки узора проектора (одиночные яркие пиксели) подавлены медианой.
    @Test func projectorDotsSuppressed() throws {
        let frame = try SyntheticFrames.make(width: 64, height: 48) { x, y in
            let dot = x % 6 == 3 && y % 6 == 3
            let value: UInt8 = dot ? 255 : UInt8(60 + x)
            return (value, value, value)
        }
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: frame),
                                                         configuration: nightConfiguration()))
        let dot = try SyntheticFrames.pixel(out, 33, 27)
        let neighbour = try SyntheticFrames.pixel(out, 31, 27)
        #expect(abs(Int(dot[0]) - Int(neighbour[0])) < 30)
    }

    @Test func tintColorsImage() throws {
        let frame = try SyntheticFrames.make(width: 64, height: 48) { x, _ in
            let value = UInt8(x * 4)
            return (value, value, value)
        }
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: frame),
                                                         configuration: nightConfiguration(tint: .green)))
        let bright = try SyntheticFrames.pixel(out, 60, 24)
        #expect(bright[1] > bright[0] && bright[1] > bright[2])
    }

    /// Ночной режим работает только на ИК Kinect.
    @Test func nightOnlyOnInfrared() {
        var config = nightConfiguration()
        #expect(config.isNightActive && config.isActive)
        #expect(config.requirements.isEmpty)
        config.isInfrared = false
        #expect(!config.isNightActive && !config.isActive)
        config.isInfrared = true
        config.sourceHasDepth = false
        #expect(!config.isNightActive)
    }

    @Test func brightnessOfUniformFrame() throws {
        let frame = try SyntheticFrames.make(width: 32, height: 32) { _, _ in
            (128, 128, 128)
        }
        #expect(abs(FrameBrightness.average(frame) - 128.0 / 255) < 0.01)
    }
}
