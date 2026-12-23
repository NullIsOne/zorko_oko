import CoreGraphics
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// Прогон распознавателя по синтетическим позам с подставным временем (15 Гц, как анализатор): тело в метре
/// от камеры, рука «в зоне» — на 30 см ближе. Общий для тестов жестов.
protocol RecognizerRun {}

extension RecognizerRun {
    static var rate: Double { 15 }
    var aspect: Double { 4.0 / 3 }
    var body: BodyAnchors { SyntheticHands.body(depth: 1.0) }
    var inZone: Double { 0.7 }

    /// `seconds` секунд с `start`; руки на каждом кадре — `hands(номер кадра)`; `body` — другое тело (`.some(nil)` —
    /// без тела).
    func run(_ recognizer: inout GestureRecognizer, seconds: Double, start: Double = 0, body: BodyAnchors?? = nil,
             hands: (Int) -> [HandPose]) -> [GestureStep] {
        (0 ..< Int((seconds * Self.rate).rounded())).map { index in
            recognizer.process(HandsObservation(time: start + Double(index) / Self.rate, hands: hands(index),
                                                body: body ?? self.body, aspect: aspect))
        }
    }

    /// Одна и та же поза `seconds` секунд.
    func run(_ recognizer: inout GestureRecognizer, _ hands: [HandPose], seconds: Double, start: Double = 0,
             body: BodyAnchors?? = nil) -> [GestureStep] {
        run(&recognizer, seconds: seconds, start: start, body: body) { _ in hands }
    }

    func events(_ steps: [GestureStep]) -> [GestureCandidate] {
        steps.flatMap(\.events).map(\.candidate)
    }

    func labels(_ steps: [GestureStep]) -> [String] {
        events(steps).map(\.label)
    }
}
