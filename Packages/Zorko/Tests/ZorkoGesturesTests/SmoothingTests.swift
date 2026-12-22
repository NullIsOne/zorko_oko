import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Сглаживание точек One Euro: дрожание на месте гасится, быстрое движение почти не запаздывает.
@Suite(.timeLimit(.minutes(1))) struct SmoothingTests {
    /// Рука стоит, Vision дрожит на ±0,01: после фильтра разброс заметно меньше.
    @Test func jitterIsDamped() {
        var filter = OneEuroFilter()
        var outputs: [Double] = []
        for index in 0 ..< 60 {
            let jitter = index.isMultiple(of: 2) ? 0.01 : -0.01
            outputs.append(filter.filter(0.5 + jitter, time: Double(index) / 15))
        }
        let tail = outputs.suffix(30)
        let spread = (tail.max() ?? 0) - (tail.min() ?? 0)
        #expect(spread < 0.01)
    }

    /// Быстрый взмах (половина кадра за 0,4 с): отставание к концу меньше 5 % кадра.
    @Test func fastMotionHasLittleLag() {
        var filter = OneEuroFilter()
        var last = 0.0
        for index in 0 ... 6 {
            last = filter.filter(0.2 + 0.5 * Double(index) / 6, time: Double(index) / 15)
        }
        #expect(abs(last - 0.7) < 0.05)
    }

    /// Две руки сопоставляются со своими прошлыми: сглаживание одной не тянет другую.
    @Test func handsKeepTheirTracks() {
        var smoother = HandSmoother()
        let left = SyntheticHands.palm(wrist: CGPoint(x: 0.3, y: 0.7))
        let right = SyntheticHands.fist(wrist: CGPoint(x: 0.7, y: 0.7))
        _ = smoother.smooth([left, right], time: 0)
        let swapped = smoother.smooth([right, left], time: 1.0 / 15)
        #expect(swapped == [right, left])
    }
}
