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

    static func averageMilliseconds(runs: Int, _ body: () -> Void) -> Double {
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0 ..< runs {
                body()
            }
        }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return seconds / Double(runs) * 1000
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
        let average = Self.averageMilliseconds(runs: 10) {
            _ = processor.depthPersonMask(for: frame, configuration: configuration)
        }
        #expect(average < 15, "маска Kinect \(average) мс")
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
        let average = Self.averageMilliseconds(runs: 10) {
            _ = processor.process(frame, configuration: configuration)
        }
        #expect(average < 25, "\(background.rawValue): \(average) мс")
    }
}
