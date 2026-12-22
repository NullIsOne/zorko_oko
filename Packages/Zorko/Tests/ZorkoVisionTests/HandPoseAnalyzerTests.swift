import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoVision

/// Анализатор рук на синтетике: Vision подменён, время подставное, глубина — синтетическая `DepthFrame`.
@Suite(.timeLimit(.minutes(1))) struct HandPoseAnalyzerTests {
    /// Глубина 64×48: везде `background` мм, в прямоугольниках — своя глубина (позже в списке — поверх).
    func depth(_ regions: [(CGRect, UInt16)], background: UInt16 = 3000) -> DepthFrame {
        let width = 64, height = 48
        var mm = [UInt16](repeating: background, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let point = CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height))
                for (rect, value) in regions where rect.contains(point) {
                    mm[y * width + x] = value
                }
            }
        }
        return DepthFrame(width: width, height: height, millimeters: mm)
    }

    /// Vision: начало слева снизу → кадр сверху вниз; зеркало меняет x; неуверенная точка — не найдена.
    @Test func visionPointToFrame() {
        let point = HandPoseAnalyzer.framePoint(CGPoint(x: 0.2, y: 0.9), confidence: 0.8)
        #expect(abs(point.x - 0.2) < 1e-9)
        #expect(abs(point.y - 0.1) < 1e-9)
        #expect(point.confidence == 0.8)
        let mirrored = HandPoseAnalyzer.framePoint(CGPoint(x: 0.2, y: 0.9), confidence: 0.8, mirrored: true)
        #expect(abs(mirrored.x - 0.8) < 1e-9)
        #expect(abs(mirrored.y - 0.1) < 1e-9)
        #expect(!HandPoseAnalyzer.framePoint(CGPoint(x: 0.2, y: 0.9), confidence: 0.1).isFound)
    }

    /// Медиана глубины в прямоугольнике не считает нули; пустой прямоугольник — нет данных.
    @Test func depthMedianSkipsHoles() {
        let rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var frame = depth([(rect, 800)])
        var mm = frame.millimeters
        for index in stride(from: 0, to: mm.count, by: 3) {
            mm[index] = DepthFrame.noValue
        }
        frame = DepthFrame(width: frame.width, height: frame.height, millimeters: mm)
        #expect(frame.medianMeters(in: rect) == 0.8)
        #expect(frame.medianMeters(in: CGRect(x: 2, y: 2, width: 1, height: 1)) == nil)
    }

    /// Глубина ладони — у самой ладони, а не фона между пальцами; торс — тело, даже когда рука перед грудью.
    @Test func handAndTorsoDepth() throws {
        let body = SyntheticHands.body(center: CGPoint(x: 0.5, y: 0.45), width: 0.4)
        let hand = SyntheticHands.palm(wrist: CGPoint(x: 0.45, y: 0.75), size: 0.12)
        let palm = hand.palmCenter
        let frame = depth([
            (CGRect(x: 0.25, y: 0.4, width: 0.5, height: 0.6), 1000),
            (CGRect(x: palm.x - 0.08, y: palm.y - 0.1, width: 0.16, height: 0.25), 700),
        ])
        let detection = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: body), depth: frame, aspect: 4.0 / 3)
        #expect(detection.hands[0].depth == 0.7)
        #expect(detection.body?.depth == 1.0)
        // Без глубины (вебка) — как было.
        let webcam = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: body), depth: nil, aspect: 4.0 / 3)
        #expect(webcam.hands[0].depth == nil)
        // Одно плечо закрыто рукой — торс по другому плечу и шее, глубина тела есть.
        var oneShoulder = body
        oneShoulder.rightShoulder = .missing
        let width = try #require(body.torso?.width), halfWidth = try #require(oneShoulder.torso?.width)
        #expect(abs(halfWidth - width) < 1e-9)
        let half = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: oneShoulder), depth: frame, aspect: 4.0 / 3)
        #expect(half.body?.depth == 1.0)
        oneShoulder.neck = .missing
        #expect(oneShoulder.torso == nil)
    }

    /// Глубина кончиков пальцев — у кончиков: пальцы, направленные к камере, ближе ладони.
    @Test func fingertipDepth() {
        let hand = SyntheticHands.palm(wrist: CGPoint(x: 0.45, y: 0.75), size: 0.12)
        let palm = hand.palmCenter
        let tips = [HandPose.Joint.indexTip, .middleTip, .ringTip, .littleTip].map { hand[$0] }
        let top = tips.map(\.y).min() ?? 0, bottom = tips.map(\.y).max() ?? 0
        let frame = depth([
            (CGRect(x: palm.x - 0.08, y: palm.y - 0.1, width: 0.16, height: 0.25), 700),
            (CGRect(x: 0.3, y: top - 0.03, width: 0.3, height: bottom - top + 0.06), 620),
        ])
        let detection = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: nil), depth: frame, aspect: 4.0 / 3)
        #expect(detection.hands[0].depth == 0.7)
        #expect(detection.hands[0].tipDepth == 0.62)
        let noDepth = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: nil), depth: nil, aspect: 4.0 / 3)
        #expect(noDepth.hands[0].tipDepth == nil)
    }

    /// Плоскость ладони — глубина у запястья и костяшек: ладонь, наклонённая от камеры к пальцам, дальше у костяшек.
    @Test func palmPlaneDepth() throws {
        let hand = SyntheticHands.palm(wrist: CGPoint(x: 0.45, y: 0.75), size: 0.2)
        // Глубина растёт снизу вверх по кадру: 1 м внизу, 2 м вверху.
        let width = 64, height = 48
        let mm = (0 ..< width * height).map { UInt16(2000 - 1000 * (Double($0 / width) + 0.5) / Double(height)) }
        let frame = DepthFrame(width: width, height: height, millimeters: mm)
        let detection = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: nil), depth: frame, aspect: 4.0 / 3)
        let plane = try #require(detection.hands[0].palmPlane)
        let wrist = try #require(plane.wrist), index = try #require(plane.indexKnuckle)
        let little = try #require(plane.littleKnuckle)
        #expect(abs(wrist - (2 - hand[.wrist].y)) < 0.03)
        #expect(abs(index - (2 - hand[.indexMCP].y)) < 0.03)
        #expect(index > wrist + 0.05 && little > wrist + 0.05)
        let noDepth = HandPoseAnalyzer.withDepth(.init(hands: [hand], body: nil), depth: nil, aspect: 4.0 / 3)
        #expect(noDepth.hands[0].palmPlane == nil)
        // Запись до этого поля читается: плоскости нет.
        var json = try #require(String(data: JSONEncoder().encode(hand), encoding: .utf8))
        json = json.replacingOccurrences(of: ",\"palmPlane\":null", with: "")
        let old = try JSONDecoder().decode(HandPose.self, from: Data(json.utf8))
        #expect(old.palmPlane == nil)
    }

    /// Без `.hands` (жесты выключены) Vision не запускается; с ними — не чаще 15 раз в секунду по подставным часам,
    /// результат прикладывается к кадру и уходит в `onObservation`.
    @Test func runsOnlyWhenRequestedAndRateLimited() throws {
        let time = Box<TimeInterval>(0)
        let observations = Box<[HandsObservation]>([])
        let hand = SyntheticHands.palm()
        let analyzer = HandPoseAnalyzer(next: nil, minimumInterval: HandPoseAnalyzer.defaultMinimumInterval,
                                        recognize: { _ in .init(hands: [hand], body: nil) }, clock: { time.value })
        analyzer.onObservation = { observation in observations.update { $0.append(observation) } }
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        for step in 0 ..< 25 {
            time.value = Double(step) * 0.04
            _ = analyzer.analyze(frame, requirements: [.personMask])
            analyzer.waitUntilIdle()
        }
        #expect(analyzer.runCount == 0)
        var last = frame
        for step in 0 ..< 25 {
            time.value = 10 + Double(step) * 0.04
            last = analyzer.analyze(frame, requirements: [.hands])
            analyzer.waitUntilIdle()
        }
        // 25 кадров в секунду, запуск через кадр: 0; 0,08; …; 0,96.
        #expect(analyzer.runCount == 13)
        #expect(observations.value.count == 13)
        #expect(observations.value.last?.aspect == 4.0 / 3)
        #expect(last.hands == [hand])
        // Жесты выключили — прежние руки к кадру не прикладываются.
        #expect(analyzer.analyze(frame, requirements: []).hands.isEmpty)
        #expect(analyzer.analyze(frame, requirements: [.hands]).hands.isEmpty)
    }

    /// Kinect-датчик при вебке: его кадры только распознаются (в `onObservation`), а кадры вебки без `.hands`
    /// результаты датчика не сбрасывают.
    @Test func backgroundSensorFrames() throws {
        let time = Box<TimeInterval>(0)
        let observations = Box<Int>(0)
        let analyzer = HandPoseAnalyzer(next: nil, minimumInterval: HandPoseAnalyzer.defaultMinimumInterval,
                                        recognize: { _ in .init(hands: [SyntheticHands.fist()], body: nil) },
                                        clock: { time.value })
        analyzer.onObservation = { _ in observations.update { $0 += 1 } }
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        for step in 0 ..< 10 {
            time.value = Double(step) * 0.1
            analyzer.analyzeInBackground(frame)
            let webcam = analyzer.analyze(frame, requirements: [])
            #expect(webcam.hands.isEmpty)
            analyzer.waitUntilIdle()
        }
        #expect(analyzer.runCount == 10)
        #expect(observations.value == 10)
    }

    /// Пока прошлый запрос идёт, кадры не ждут и Vision не запускается второй раз.
    @Test func skipsWhileBusy() throws {
        let time = Box<TimeInterval>(0)
        let gate = DispatchSemaphore(value: 0)
        let analyzer = HandPoseAnalyzer(next: nil, minimumInterval: 0, recognize: { _ in
            gate.wait()
            return .init(hands: [], body: nil)
        }, clock: { time.value })
        let frame = VideoFrame(pixelBuffer: try SyntheticFrames.bars(width: 64, height: 48))
        for step in 0 ..< 5 {
            time.value = Double(step)
            _ = analyzer.analyze(frame, requirements: [.hands])
        }
        #expect(analyzer.runCount == 1)
        gate.signal()
        analyzer.waitUntilIdle()
    }
}
