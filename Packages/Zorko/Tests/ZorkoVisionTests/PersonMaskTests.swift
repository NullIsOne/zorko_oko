import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoVision

@Suite struct MaskMathTests {
    /// Карта меток 4×2: человек 1 занимает 2 пикселя, человек 2 — 3.
    func labels() -> CVPixelBuffer? {
        MaskBuffers.make(width: 4, height: 2, bytes: [0, 1, 1, 0,
                                                      2, 2, 2, 0])
    }

    @Test func largestLabelIsBiggestInstance() throws {
        let labelMap = try #require(labels())
        #expect(MaskMath.largestLabel(labelMap) == 2)
        let empty = try #require(MaskBuffers.make(width: 2, height: 1, bytes: [0, 0]))
        #expect(MaskMath.largestLabel(empty) == nil)
    }

    /// «Невидимая стена» на вебке: остальные люди убираются, а края самого крупного (метка 0 в грубой
    /// карте меток) остаются.
    @Test func keepOnlyLargestPerson() throws {
        // Маска вдвое крупнее карты меток: 8×4, вся «человек».
        let mask = try #require(MaskBuffers.make(width: 8, height: 4, bytes: [UInt8](repeating: 255, count: 32)))
        let labelMap = try #require(labels())
        let out = try #require(MaskMath.keepLargestInstance(mask: mask, labels: labelMap))
        let bytes = MaskBuffers.bytes(of: out)
        // Строка 0 (метки 0 1 1 0): посередине человек 1 убран, по краям фон карты меток — маска осталась.
        #expect(bytes[0] == 255)
        #expect(bytes[3] == 0 && bytes[4] == 0)
        #expect(bytes[7] == 255)
        // Строка 3 (метки 2 2 2 0): самый крупный человек и фон остались целиком.
        #expect(Array(bytes[24 ..< 32]).allSatisfy { $0 > 200 })
    }
}

@Suite struct PersonMaskAnalyzerTests {
    /// Без требования маски Vision не запускается и кадр идёт как есть.
    @Test func noRequirementsNoVision() throws {
        let analyzer = PersonMaskAnalyzer()
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        let result = analyzer.analyze(frame, requirements: [.depth])
        #expect(result.personMask == nil)
        #expect(analyzer.averageMilliseconds == 0)
    }

    /// С требованием маска появляется (на синтетике без людей — пустая, но того же формата).
    /// Смена требований сбрасывает прежнюю маску.
    @Test func maskRequestedProducesMask() throws {
        let analyzer = PersonMaskAnalyzer(minimumInterval: 0)
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 640, height: 480))
        // Vision считает асинхронно: первый кадр уходит без маски, следующий получает готовую.
        #expect(analyzer.analyze(frame, requirements: [.personMask]).personMask == nil)
        analyzer.waitUntilIdle()
        let result = analyzer.analyze(frame, requirements: [.personMask])
        let mask = try #require(result.personMask)
        #expect(analyzer.averageMilliseconds > 0)
        #expect(CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8)
        analyzer.waitUntilIdle()
        #expect(analyzer.analyze(frame, requirements: [.personMask, .largestPersonOnly]).personMask == nil)
    }
}

@Suite struct VisionRateTests {
    /// Регрессия 17.12: Vision без предела считал почти на каждый кадр (~20% процессора).
    /// Чаще `minimumInterval` новое распознавание не запускается.
    @Test func visionRateLimited() throws {
        let analyzer = PersonMaskAnalyzer(minimumInterval: 10)
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 320, height: 240))
        _ = analyzer.analyze(frame, requirements: [.personMask])
        analyzer.waitUntilIdle()
        for _ in 0 ..< 5 {
            _ = analyzer.analyze(frame, requirements: [.personMask])
            analyzer.waitUntilIdle()
        }
        #expect(analyzer.runCount == 1)
    }
}

@Suite struct VisionEdgeRateTests {
    /// С глубиной Vision уточняет только край — его предел вдвое строже: за окно, где без глубины
    /// успевает два запуска, с глубиной проходит один.
    ///
    /// Время подставное, шаг 50 мс: результат не зависит от того, сколько длится один запуск Vision
    /// (раньше по настенным часам тест падал на медленной машине CI и на загруженном Mac).
    @Test func depthHalvesVisionRate() throws {
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 320, height: 240))
        func runs(_ requirements: FrameRequirements) -> Int {
            let time = TestClock()
            let analyzer = PersonMaskAnalyzer(minimumInterval: 0.3) { time.now }
            // Окно 0,45 с: кадры в 0, 0,05 … 0,45.
            for step in 0 ... 9 {
                time.now = Double(step) * 0.05
                _ = analyzer.analyze(frame, requirements: requirements)
                analyzer.waitUntilIdle()
            }
            return analyzer.runCount
        }
        #expect(runs([.personMask]) == 2)
        #expect(runs([.depth, .personMask]) == 1)
    }
}

/// Подставные часы для предела частоты Vision.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimeInterval = 0

    var now: TimeInterval {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Suite struct VisionQualityTests {
    /// С глубиной (Kinect) Vision уточняет только край — `.fast`; вебка — вся маска, `.balanced`.
    @Test func fastForEdgeOnlyBalancedForWebcam() {
        #expect(PersonMaskAnalyzer.quality(for: [.depth, .personMask]) == .fast)
        #expect(PersonMaskAnalyzer.quality(for: [.personMask]) == .balanced)
        #expect(PersonMaskAnalyzer.quality(for: [.personMask, .largestPersonOnly]) == .balanced)
    }
}
