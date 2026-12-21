import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoVision

/// Детектор присутствия на синтетических рамках и глубине; Vision подменён, время подставное.
@Suite(.timeLimit(.minutes(1))) struct PresenceDetectorTests {
    /// Глубина 64×48: везде `background` мм, в прямоугольнике `person` (доли кадра) — `distance` мм.
    func depth(person: CGRect, distance: UInt16, background: UInt16 = 3500) -> DepthFrame {
        let width = 64, height = 48
        var mm = [UInt16](repeating: background, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width where person.contains(CGPoint(x: (Double(x) + 0.5) / Double(width),
                                                              y: (Double(y) + 0.5) / Double(height))) {
                mm[y * width + x] = distance
            }
        }
        return DepthFrame(width: width, height: height, millimeters: mm)
    }

    let box = CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.6)

    @Test func personAtDeskIsPresent() {
        let observation = PresenceDetector.decide(boxes: [box], depth: depth(person: box, distance: 900), time: 5)
        #expect(observation == .init(present: true, box: box, time: 5))
    }

    /// Человек в телевизоре или за окном (по глубине дальше 2,5 м) «здесь» не делает.
    @Test func farPersonIsNotPresent() {
        let observation = PresenceDetector.decide(boxes: [box], depth: depth(person: box, distance: 3200), time: 5)
        #expect(!observation.present)
        #expect(observation.box == nil)
    }

    /// Без глубины (вебка) — по рамке; крошечные рамки (фото на стене) не считаются; никого — нет.
    @Test func webcamDecidesByBox() {
        #expect(PresenceDetector.decide(boxes: [box], depth: nil, time: 0).present)
        #expect(!PresenceDetector.decide(boxes: [CGRect(x: 0.1, y: 0.1, width: 0.05, height: 0.05)], depth: nil, time: 0).present)
        #expect(!PresenceDetector.decide(boxes: [], depth: nil, time: 0).present)
    }

    /// Среди рамок берётся ближняя крупная: дальний крупный человек не мешает ближнему.
    @Test func nearPersonAmongMany() {
        let far = CGRect(x: 0, y: 0, width: 0.5, height: 0.9)
        let near = CGRect(x: 0.6, y: 0.3, width: 0.3, height: 0.5)
        var frame = depth(person: far, distance: 4000)
        let nearDepth = depth(person: near, distance: 1000)
        frame = DepthFrame(width: frame.width, height: frame.height,
                           millimeters: zip(frame.millimeters, nearDepth.millimeters).map { min($0, $1) })
        #expect(PresenceDetector.decide(boxes: [far, near], depth: frame, time: 0).box == near)
    }

    /// Выключен — Vision не запускается; включён — не чаще 5 раз в секунду по подставным часам.
    @Test func runsOnlyWhenEnabledAndRateLimited() throws {
        let time = Box<TimeInterval>(0)
        let calls = Box(0)
        let observations = Box<[PresenceDetector.Observation]>([])
        let detector = PresenceDetector(next: nil, recognize: { _ in
            calls.update { $0 += 1 }
            return []
        }, clock: { time.value })
        detector.onObservation = { observation in observations.update { $0.append(observation) } }
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        _ = detector.analyze(frame, requirements: [])
        detector.waitUntilIdle()
        #expect(calls.value == 0)
        detector.isEnabled = true
        for step in 0 ..< 30 {
            time.value = Double(step) / 30
            _ = detector.analyze(frame, requirements: [])
            detector.waitUntilIdle()
        }
        #expect(calls.value == 5)
        #expect(observations.value.count == 5)
        #expect(observations.value.allSatisfy { !$0.present })
    }

    /// Кадр Kinect с глубиной через сам детектор: та же рамка Vision на 3,2 м не засчитывается, на 0,9 м — да.
    @Test func kinectFrameUsesDepthThreshold() throws {
        let time = Box<TimeInterval>(0)
        let observations = Box<[PresenceDetector.Observation]>([])
        let detector = PresenceDetector(next: nil, recognize: { [box] _ in [box] }, clock: { time.value })
        detector.onObservation = { observation in observations.update { $0.append(observation) } }
        detector.isEnabled = true
        let pixels = try SyntheticFrames.bars(width: 64, height: 48)
        for (step, distance) in [UInt16(3200), 900].enumerated() {
            time.value = Double(step)
            let frame = VideoFrame(pixelBuffer: pixels, depth: depth(person: box, distance: distance))
            _ = detector.analyze(frame, requirements: [])
            detector.waitUntilIdle()
        }
        #expect(observations.value.map(\.present) == [false, true])
    }
}
