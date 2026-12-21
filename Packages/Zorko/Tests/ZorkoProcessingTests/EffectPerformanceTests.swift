import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Регрессия 17.12: с эффектом на Kinect выход падал до 4–5 к/с, эффекты занимали 185–200 мс на кадр —
/// маска считалась циклами по пикселям на Swift, а пакет в отладке собирается без оптимизаций.
/// Бюджет кадра при 30 к/с — 33 мс на всё (Vision + маска + эффект + растяжение).
@Suite(.serialized) struct EffectPerformanceTests {
    /// Глубина 640×480: человек ближе 1 м по центру, фон 2 м, рамка без данных и дыры.
    static func kinectDepth() -> DepthFrame {
        let width = 640, height = 480
        var mm = [UInt16](repeating: 2000, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                if x < 8 || (x > 200 && x < 440 && y > 80) {
                    mm[y * width + x] = x < 8 || (x + y) % 37 == 0 ? 0 : 850
                }
            }
        }
        return DepthFrame(width: width, height: height, millimeters: mm)
    }

    static func visionMask() -> CVPixelBuffer? {
        var mask = Mask8(width: 512, height: 384)
        for y in 70 ..< 384 {
            for x in 150 ..< 360 {
                mask.bytes[y * 512 + x] = 255
            }
        }
        return mask.pixelBuffer()
    }

    /// Лучшее время одного прохода из `runs`, мс. Не среднее: чужая нагрузка (раннер CI, сборка рядом)
    /// только прибавляет время отдельным проходам, а лучший проход показывает цену самого кода —
    /// регрессия вроде 185 мс на кадр видна в каждом проходе и в лучшем тоже.
    static func bestMilliseconds(runs: Int, _ body: () -> Void) -> Double {
        let clock = ContinuousClock()
        var best = Double.infinity
        for _ in 0 ..< runs {
            let elapsed = clock.measure(body)
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            best = min(best, seconds * 1000)
        }
        return best
    }

    /// Маска Kinect целиком: порог, дыры, морфология, края Vision, сглаживание.
    @Test func kinectMaskPathFitsBudget() throws {
        let processor = EffectProcessor()
        var settings = EffectSettings()
        settings.background = .blur
        let configuration = EffectsConfiguration(settings: settings, sourceHasDepth: true)
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480),
                               depth: Self.kinectDepth(), personMask: Self.visionMask())
        _ = processor.depthPersonMask(for: frame, configuration: configuration)
        let best = Self.bestMilliseconds(runs: 10) {
            _ = processor.depthPersonMask(for: frame, configuration: configuration)
        }
        #expect(best < 15, "маска Kinect \(best) мс")
    }

    /// Полный проход эффекта (маска + Core Image + рендер в буфер) для каждого фона.
    @Test(arguments: [EffectSettings.Background.blur, .replace, .remove])
    func effectFitsBudget(background: EffectSettings.Background) throws {
        let processor = EffectProcessor()
        var settings = EffectSettings()
        settings.background = background
        let configuration = EffectsConfiguration(settings: settings, sourceHasDepth: true)
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480),
                               depth: Self.kinectDepth(), personMask: Self.visionMask())
        // Первые кадры компилируют шейдеры Core Image.
        for _ in 0 ..< 3 {
            _ = processor.process(frame, configuration: configuration)
        }
        let best = Self.bestMilliseconds(runs: 10) {
            _ = processor.process(frame, configuration: configuration)
        }
        #expect(best < 25, "\(background.rawValue): \(best) мс")
    }
}
