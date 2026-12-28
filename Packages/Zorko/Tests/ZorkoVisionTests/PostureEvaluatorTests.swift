import CoreGraphics
import Foundation
import Testing
import ZorkoCore
@testable import ZorkoVision

/// Прогон оценки с подставным временем: положения подаются 2 раза в секунду.
struct PostureRun {
    let source: PostureSource
    let reference: PostureReference?
    var evaluator = PostureEvaluator()
    var time: TimeInterval = 100
    /// Когда состояние менялось (от начала прогона) и на какое.
    var changes: [(time: TimeInterval, state: PostureState)] = []
    var last = PostureReading(time: 0, state: .noReference)

    /// `position(доля 0…1)` — положение по ходу отрезка; nil — лица нет.
    mutating func feed(_ seconds: TimeInterval, _ position: (Double) -> PosturePosition?) {
        let steps = Int(seconds * 2)
        for step in 0 ..< steps {
            let before = evaluator.state
            let sample = position(Double(step) / Double(max(steps - 1, 1))).map {
                PostureSample(time: time, source: source, position: $0)
            }
            last = evaluator.update(sample, reference: reference, time: time)
            if last.state != before {
                changes.append((time - 100, last.state))
            }
            time += 0.5
        }
    }

    var states: [PostureState] { changes.map(\.state) }
}

@Suite struct PostureEvaluatorTests {
    static let kinectStraight = PosturePosition.depth(height: 10, distance: 80)
    static let kinectSlouch = PosturePosition.depth(height: 2, distance: 70)
    static let webcamStraight = PosturePosition.face(center: 0.6, size: 0.3)
    static let webcamSlouch = PosturePosition.face(center: 0.55, size: 0.34)

    func kinect(reference: PosturePosition? = Self.kinectStraight) -> PostureRun {
        PostureRun(source: .kinect, reference: reference.map { PostureReference(position: $0) })
    }

    /// Обе ветки: ровно → сутулость 30 с → плохо → ровно 3 с → хорошо.
    @Test(arguments: [(PostureSource.kinect, PostureEvaluatorTests.kinectStraight, PostureEvaluatorTests.kinectSlouch),
                      (.camera(id: "cam"), PostureEvaluatorTests.webcamStraight, PostureEvaluatorTests.webcamSlouch)])
    func slouchAndRecover(source: PostureSource, straight: PosturePosition, slouch: PosturePosition) {
        var run = PostureRun(source: source, reference: PostureReference(position: straight))
        run.feed(60) { _ in straight }
        #expect(run.states == [.good])
        run.feed(60) { _ in slouch }
        #expect(run.states == [.good, .bad])
        #expect(run.changes[1].time >= 90 && run.changes[1].time <= 93)
        run.feed(10) { _ in straight }
        #expect(run.states == [.good, .bad, .good])
        #expect(run.changes[2].time >= 123 && run.changes[2].time <= 126)
    }

    /// Медленное сползание: 8 см вниз и 10 см вперёд за 5 минут — всё равно плохо, эталон не «плывёт».
    @Test func slowSlide() {
        var run = kinect()
        run.feed(300) { .depth(height: 10 - 8 * $0, distance: 80 - 10 * $0) }
        #expect(run.states == [.good, .bad])
    }

    /// Наклонился на 20 с (поднял ручку) — не срабатывает; отсчёт начинается заново.
    @Test func shortLeanIsIgnored() {
        var run = kinect()
        for _ in 0 ..< 4 {
            run.feed(20) { _ in Self.kinectSlouch }
            run.feed(6) { _ in Self.kinectStraight }
        }
        #expect(run.states == [.good])
        #expect(run.last.slouchingFor == 0)
    }

    /// Гистерезис: выпрямление на 1–2 с отсчёт не сбрасывает и плохую позу не снимает.
    @Test func shortStraighteningKeepsCounting() {
        var run = kinect()
        run.feed(20) { _ in Self.kinectSlouch }
        run.feed(1.5) { _ in Self.kinectStraight }
        run.feed(12) { _ in Self.kinectSlouch }
        #expect(run.states == [.good, .bad])
        run.feed(2) { _ in Self.kinectStraight }
        run.feed(10) { _ in Self.kinectSlouch }
        #expect(run.states == [.good, .bad])
    }

    /// На самой границе порога состояние не дрожит.
    @Test func borderDoesNotFlicker() {
        var run = kinect()
        run.feed(35) { _ in Self.kinectSlouch }
        #expect(run.states == [.good, .bad])
        // 4,5 и 5,5 см вниз вокруг порога 5 см: выше отпускания (3,5 см) — всё ещё сутулость.
        for _ in 0 ..< 10 {
            run.feed(3) { _ in .depth(height: 5.5, distance: 75) }
            run.feed(3) { _ in .depth(height: 4.5, distance: 75) }
        }
        #expect(run.states == [.good, .bad])
    }

    /// Сутулость — оба признака вместе: только ниже (откинулся) или только ближе (придвинулся) не считается.
    @Test func needsBothSigns() {
        var run = kinect()
        run.feed(60) { _ in .depth(height: 0, distance: 90) }
        run.feed(60) { _ in .depth(height: 10, distance: 60) }
        #expect(run.states == [.good])
        var webcam = PostureRun(source: .camera(id: "cam"), reference: PostureReference(position: Self.webcamStraight))
        webcam.feed(60) { _ in .face(center: 0.5, size: 0.28) }
        webcam.feed(60) { _ in .face(center: 0.6, size: 0.4) }
        #expect(webcam.states == [.good])
    }

    /// Лицо пропало — «не видно» через 3 с; короткий пропуск не виден. Вернулся скоро — прежнее состояние,
    /// через минуту — всё сначала.
    @Test func faceLoss() {
        var run = kinect()
        run.feed(35) { _ in Self.kinectSlouch }
        run.feed(2) { _ in nil }
        run.feed(2) { _ in Self.kinectSlouch }
        #expect(run.states == [.good, .bad])
        run.feed(10) { _ in nil }
        #expect(run.states == [.good, .bad, .notVisible])
        run.feed(1) { _ in Self.kinectSlouch }
        #expect(run.states == [.good, .bad, .notVisible, .bad])
        run.feed(60) { _ in nil }
        run.feed(25) { _ in Self.kinectSlouch }
        #expect(run.states == [.good, .bad, .notVisible, .bad, .notVisible, .good])
        run.feed(10) { _ in Self.kinectSlouch }
        #expect(run.states.last == .bad)
    }

    /// Одиночный промах Vision (чужая рамка на один кадр) медиану не сдвигает.
    @Test func singleOutlier() {
        var run = kinect()
        run.feed(5) { _ in Self.kinectStraight }
        run.feed(0.5) { _ in .depth(height: -40, distance: 30) }
        #expect((run.last.deviation?.drop ?? 99) < 1)
    }

    /// Нет эталона — ни хорошо, ни плохо, но положение видно (его можно запомнить).
    @Test func noReference() {
        var run = kinect(reference: nil)
        run.feed(60) { _ in Self.kinectSlouch }
        #expect(run.last.state == .noReference)
        #expect(run.last.position == Self.kinectSlouch)
        // Эталон другого вида (рамка лица против глубины) — тоже не сравнить.
        var mixed = kinect(reference: Self.webcamStraight)
        mixed.feed(60) { _ in Self.kinectSlouch }
        #expect(mixed.last.state == .noReference)
    }

    /// Чувствительность двигает порог: 4 см вниз и 3 см вперёд — сутулость только на «высокой».
    @Test func sensitivity() {
        for (sensitivity, expected) in [(PostureSensitivity.low, PostureState.good), (.medium, .good), (.high, .bad)] {
            var run = kinect()
            run.evaluator.sensitivity = sensitivity
            run.feed(40) { _ in .depth(height: 6, distance: 77) }
            #expect(run.last.state == expected, "\(sensitivity)")
        }
    }
}

@Suite struct PosturePositionTests {
    /// Рамка лица 0,2 × 0,3 с центром (0,5, `centerY`), начало внизу слева.
    func box(centerY: Double) -> CGRect {
        CGRect(x: 0.4, y: centerY - 0.15, width: 0.2, height: 0.3)
    }

    /// Глубина 64 × 48: верхняя половина кадра — `top` мм, нижняя — `bottom` мм.
    func depth(top: UInt16, bottom: UInt16) -> DepthFrame {
        DepthFrame(width: 64, height: 48, millimeters: (0 ..< 48).flatMap { row in
            [UInt16](repeating: row < 24 ? top : bottom, count: 64)
        })
    }

    let size = CGSize(width: 640, height: 480)

    @Test func webcamUsesFaceBox() throws {
        let position = PosturePosition.measure(face: box(centerY: 0.6), frameSize: size, depth: nil, source: .camera(id: "cam"))
        guard case let .face(center, height) = try #require(position) else {
            Issue.record("ожидалась рамка лица")
            return
        }
        #expect(abs(center - 0.6) < 1e-9 && abs(height - 0.3) < 1e-9)
    }

    /// Глубина берётся из той же половины кадра, что лицо (у Vision начало внизу, у глубины — сверху);
    /// высота — над осью камеры.
    @Test func kinectUsesDepth() throws {
        let frame = depth(top: 800, bottom: 2000)
        let position = PosturePosition.measure(face: box(centerY: 0.8), frameSize: size, depth: frame, source: .kinect)
        guard case let .depth(height, distance) = try #require(position) else {
            Issue.record("ожидалась глубина")
            return
        }
        #expect(abs(distance - 80) < 1e-9)
        // 0,3 кадра над серединой: 0,6 · tan(31°) · 480/640 · 80 см.
        #expect(abs(height - 21.63) < 0.05)
    }

    @Test func kinectWithoutDepthIsNotVisible() {
        for depth in [nil, depth(top: 0, bottom: 900)] {
            #expect(PosturePosition.measure(face: box(centerY: 0.8), frameSize: size, depth: depth, source: .kinect) == nil)
        }
    }
}
