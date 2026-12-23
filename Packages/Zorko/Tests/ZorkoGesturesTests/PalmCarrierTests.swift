import CoreGraphics
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Предмет на ладони прилипает к руке после появления (15 Гц, подставное время).
@Suite(.timeLimit(.minutes(1))) struct PalmCarrierTests: RecognizerRun {
    /// Предмет появился: распознаватель с ним на руке.
    func carrying() -> GestureRecognizer {
        var recognizer = GestureRecognizer()
        let steps = run(&recognizer, seconds: 1) { _ in [SyntheticHands.palmUp(depth: inZone)] }
        #expect(labels(steps) == ["🫴"])
        #expect(steps.last?.held?.gesture == .palmItem)
        return recognizer
    }

    /// Предмет следует за рукой, даже когда ладонь перевернули стоя (это была бы «5»): цифр рука с предметом
    /// не даёт.
    @Test func followsAndTurnedPalmKeepsItem() throws {
        var recognizer = carrying()
        let moving = run(&recognizer, seconds: 1.5, start: 1) { index in
            [SyntheticHands.palm(wrist: CGPoint(x: 0.55 - Double(index) * 0.01, y: 0.75), depth: inZone)]
        }
        #expect(labels(moving).isEmpty)
        #expect(moving.allSatisfy { $0.held?.gesture == .palmItem })
        let end = try #require(moving.last?.held?.position)
        #expect(abs(end.x - SyntheticHands.palm(wrist: CGPoint(x: 0.33, y: 0.75)).palmCenter.x) < 0.03)
    }

    /// Рука пропала меньше чем на `lossTime` — предмет на месте; дольше — убран.
    @Test func shortLossKeepsLongLossDrops() {
        var recognizer = carrying()
        let short = run(&recognizer, seconds: 0.6, start: 1) { _ in [] }
        #expect(short.allSatisfy { $0.held?.gesture == .palmItem })
        let back = run(&recognizer, seconds: 0.3, start: 1.6) { _ in [SyntheticHands.palmUp(tilt: 40, depth: inZone)] }
        #expect(back.allSatisfy { $0.held?.gesture == .palmItem })
        let long = run(&recognizer, seconds: 1.2, start: 1.9) { _ in [] }
        #expect(long.first?.held?.gesture == .palmItem)
        #expect(long.last?.held == nil)
        #expect(long.allSatisfy { $0.crushed == nil })
    }

    /// Кулак на руке с предметом давит его: в шаге место предмета, предмета больше нет, «кулак» не жест.
    @Test func fistCrushes() throws {
        var recognizer = carrying()
        let steps = run(&recognizer, seconds: 1, start: 1) { _ in [SyntheticHands.fist(wrist: CGPoint(x: 0.55, y: 0.72), depth: inZone)] }
        let crushed = try #require(steps.compactMap(\.crushed).first)
        #expect(crushed.gesture == .palmItem)
        #expect(steps.compactMap(\.crushed).count == 1)
        #expect(steps.last?.held == nil)
        #expect(labels(steps).isEmpty)
    }

    /// Вторая рука, пока предмет на первой, показывает цифры как обычно, а второго предмета нет.
    @Test func otherHandStillCounts() {
        var recognizer = carrying()
        let steps = run(&recognizer, seconds: 1.2, start: 1) { _ in
            [SyntheticHands.palmUp(depth: inZone),
             SyntheticHands.counting(3, wrist: CGPoint(x: 0.25, y: 0.7), depth: inZone)]
        }
        #expect(labels(steps) == ["3"])
        #expect(steps.allSatisfy { $0.held?.gesture == .palmItem })
    }

    /// Идёт рисование — предмет не прилипает: держится, только пока держат ладонь вверх.
    @Test func noCarryWhileDrawing() {
        var recognizer = GestureRecognizer()
        recognizer.carriesItems = false
        #expect(labels(run(&recognizer, seconds: 1) { _ in [SyntheticHands.palmUp(depth: inZone)] }) == ["🫴"])
        let turned = run(&recognizer, seconds: 1, start: 1) { _ in [SyntheticHands.palm(depth: inZone)] }
        #expect(turned.last?.held?.gesture != .palmItem)
    }
}
