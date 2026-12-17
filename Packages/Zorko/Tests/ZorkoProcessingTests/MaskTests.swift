import Testing
import ZorkoCore
@testable import ZorkoProcessing

/// Глубина 64×48: фон `background` мм, человек — прямоугольник `person` мм.
func syntheticDepth(person: UInt16 = 800, background: UInt16 = 2000,
                    personRect: (x: Range<Int>, y: Range<Int>) = (16 ..< 48, 8 ..< 48),
                    edit: (inout [UInt16]) -> Void = { _ in }) -> DepthFrame {
    let width = 64, height = 48
    var mm = [UInt16](repeating: background, count: width * height)
    for y in personRect.y {
        for x in personRect.x {
            mm[y * width + x] = person
        }
    }
    edit(&mm)
    return DepthFrame(width: width, height: height, millimeters: mm)
}

@Suite struct DepthMaskTests {
    @Test func thresholdSeparatesPersonFromBackground() {
        let mask = DepthMask.make(depth: syntheticDepth(), thresholdMillimeters: 1200)
        #expect(mask[32, 30] == 255)
        #expect(mask[4, 4] == 0)
        #expect(mask[60, 30] == 0)
    }

    /// «Невидимая стена»: человек за спиной дальше порога (1,5 м при пороге 1,2 м) в маску не попадает.
    @Test func personBehindThresholdDisappears() {
        let depth = syntheticDepth { mm in
            for y in 10 ..< 40 {
                for x in 52 ..< 62 {
                    mm[y * 64 + x] = 1500
                }
            }
        }
        let mask = DepthMask.make(depth: depth, thresholdMillimeters: 1200)
        #expect(mask[57, 25] == 0)
        #expect(mask[32, 30] == 255)
    }

    /// Дыры без данных внутри силуэта (блик, «тень» проектора) заполняются, а рамка без данных
    /// по краю кадра остаётся фоном.
    @Test func holesFilledByNeighbours() {
        let depth = syntheticDepth { mm in
            for y in 25 ..< 31 {
                for x in 28 ..< 34 {
                    mm[y * 64 + x] = DepthFrame.noValue
                }
            }
            for y in 0 ..< 48 {
                for x in 0 ..< 3 {
                    mm[y * 64 + x] = DepthFrame.noValue
                }
            }
        }
        let mask = DepthMask.make(depth: depth, thresholdMillimeters: 1200)
        #expect(mask[30, 27] == 255)
        #expect(mask[1, 20] == 0)
    }

    /// Одиночная «близкая» точка шума на фоне убирается морфологией.
    @Test func speckleRemoved() {
        let depth = syntheticDepth { mm in
            mm[5 * 64 + 5] = 500
        }
        let mask = DepthMask.make(depth: depth, thresholdMillimeters: 1200)
        #expect(mask[5, 5] == 0)
    }
}

@Suite struct HybridMaskTests {
    /// Внутри силуэта решает глубина, а на краю — Vision: Vision видит волосы выше силуэта глубины
    /// и не видит угол, который глубина ошибочно захватила.
    @Test func visionRefinesEdgeOnly() {
        var depth = Mask8(width: 64, height: 48)
        var vision = Mask8(width: 64, height: 48)
        for y in 10 ..< 48 {
            for x in 16 ..< 48 {
                depth.bytes[y * 64 + x] = 255
            }
        }
        for y in 7 ..< 48 {
            for x in 16 ..< 48 {
                vision.bytes[y * 64 + x] = 255
            }
        }
        // Vision «потеряла» пятно внутри силуэта — глубина его держит.
        for y in 28 ..< 32 {
            for x in 30 ..< 34 {
                vision.bytes[y * 64 + x] = 0
            }
        }
        let hybrid = HybridMask.combine(depth: depth, vision: vision)
        #expect(hybrid[32, 8] == 255)
        #expect(hybrid[32, 30] == 255)
        #expect(hybrid[2, 2] == 0)
    }

    @Test func visionScaledToDepthSize() {
        let depth = Mask8(width: 64, height: 48, value: 0)
        let vision = Mask8(width: 32, height: 24, value: 255)
        #expect(HybridMask.combine(depth: depth, vision: vision).width == 64)
    }
}

@Suite struct MaskSmootherTests {
    @Test func blendsWithPrevious() {
        let smoother = MaskSmoother()
        _ = smoother.smooth(Mask8(width: 2, height: 1, value: 0))
        let next = smoother.smooth(Mask8(width: 2, height: 1, value: 255))
        #expect(next[0, 0] > 100 && next[0, 0] < 200)
        smoother.reset()
        #expect(smoother.smooth(Mask8(width: 2, height: 1, value: 255))[0, 0] == 255)
    }
}

@Suite struct DownsampledMaskTests {
    /// Маска вдвое меньше кадра сохраняет человека, фон и заполнение дыр.
    @Test func halfResolutionKeepsClassification() {
        let depth = syntheticDepth()
        let mask = DepthMask.make(depth: depth, thresholdMillimeters: 1200, downsample: 2)
        #expect(mask.width == 32 && mask.height == 24)
        #expect(mask[16, 15] == 255)
        #expect(mask[2, 2] == 0)
    }

    @Test func windowSizesStayOdd() {
        #expect(DepthMask.scaled(15, 2) == 7)
        #expect(DepthMask.scaled(7, 2) == 3)
        #expect(DepthMask.scaled(3, 2) == 3)
        #expect(DepthMask.scaled(15, 1) == 15)
    }
}
