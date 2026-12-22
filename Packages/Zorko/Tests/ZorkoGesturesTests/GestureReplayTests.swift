import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoTestSupport
@testable import ZorkoGestures

/// «Запись жестов для разбора» и офлайн-прогон: синтетическая запись в JSON и обратно, прогон считает то же,
/// что распознаватель вживую. Прогон по записям владельца — только если путь к ним задан
/// (`TEST_RUNNER_ZORKO_GESTURE_RECORDINGS=/путь/a.json:/путь/папка xcodebuild … test`): записи в репозиторий
/// не попадают.
@Suite(.timeLimit(.minutes(1))) struct GestureReplayTests {
    static let recordings: [URL] = (ProcessInfo.processInfo.environment["ZORKO_GESTURE_RECORDINGS"] ?? "")
        .split(separator: ":").flatMap { path -> [URL] in
            let url = URL(fileURLWithPath: String(path))
            let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [url]
            return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        }

    /// «Разговор»: руки у тела в разных позах, иногда ладонь чуть вперёд (на 10 см), затем 👍 и ✌️ в зоне.
    static func syntheticSession() -> [HandsObservation] {
        let body = SyntheticHands.body(depth: 1.0)
        var observations: [HandsObservation] = []
        var time = 0.0
        func add(_ hands: [HandPose], seconds: Double) {
            for _ in 0 ..< Int(seconds * 15) {
                observations.append(HandsObservation(time: time, hands: hands, body: body, aspect: 4.0 / 3))
                time += 1.0 / 15
            }
        }
        add([SyntheticHands.palm(rotation: 70, depth: 0.95)], seconds: 1)
        add([SyntheticHands.counting(3, depth: 0.9)], seconds: 0.6)
        add([SyntheticHands.thumbsUp(depth: 0.92)], seconds: 0.8)
        add([], seconds: 0.5)
        add([SyntheticHands.thumbsUp(depth: 0.7)], seconds: 1)
        add([], seconds: 0.5)
        add([SyntheticHands.victory(depth: 0.7)], seconds: 1)
        add([], seconds: 0.5)
        return observations
    }

    @Test func recordingRoundTripAndReplay() throws {
        var recognizer = GestureRecognizer()
        var recorder = GestureRecorder(configuration: recognizer.configuration, created: Date(timeIntervalSince1970: 0))
        var live: [String] = []
        for observation in Self.syntheticSession() {
            let step = recognizer.process(observation)
            live += step.events.map(\.candidate.label)
            recorder.append(observation, step: step)
        }
        #expect(live == ["👍", "✌️"])
        let decoded = try GestureRecording.decode(try recorder.recording.encoded())
        #expect(decoded == recorder.recording)
        #expect(decoded.frames.flatMap(\.decision.events).map(\.candidate.label) == live)

        let report = GestureReplay.run(decoded)
        #expect(report.events.map(\.candidate.label) == live)
        #expect(report.fired == ["👍": 1, "✌️": 1])
        // Позы «разговора» отсечены зоной; у 👍 у тела видно, насколько ладонь была впереди.
        let thumbMiss = report.nearMisses.first { $0.rejection.candidate.label == "👍" }
        #expect(thumbMiss?.rejection.reason == .outOfZone(.notForward))
        #expect(abs((thumbMiss?.maximumAhead ?? 0) - 0.08) < 1e-6)
        #expect(report.rejected["3"] == [.outOfZone(.notForward): 1])
        let text = GestureReplay.text(report, title: "синтетика")
        #expect(text.contains("Сработало: 2"))
        #expect(text.contains("Почти дотянули"))
        #expect(text.contains("При рисовании: линий 0, стираний 0"))

        // Другие пороги: удержание 1,2 с — ни 👍, ни ✌️ (держались по секунде).
        let strict = GestureReplay.run(decoded, configuration: GestureConfiguration(holdTime: 1.2))
        #expect(strict.firedTotal == 0)
    }

    /// Записи до 22.12 с поднятой рукой (жест убрали) читаются: незнакомый жест выпадает, кадры остаются.
    @Test func oldRecordingWithRemovedGesture() throws {
        var recorder = GestureRecorder(configuration: GestureConfiguration(), created: Date(timeIntervalSince1970: 0))
        var recognizer = GestureRecognizer()
        for observation in Self.syntheticSession().prefix(3) {
            recorder.append(observation, step: recognizer.process(observation))
        }
        let json = try #require(String(data: try recorder.recording.encoded(), encoding: .utf8))
        let raised = #"{"candidate":{"gesture":"raisedHand","position":[0.5,0.5]},"time":1}"#
        let old = json.replacingOccurrences(of: #""enabled":["#, with: #""enabled":["raisedHand","#)
            .replacingOccurrences(of: #""events":[]"#, with: #""events":[\#(raised)]"#)
        #expect(old.contains("raisedHand"))
        let decoded = try GestureRecording.decode(Data(old.utf8))
        #expect(decoded.frames.count == 3)
        #expect(decoded.configuration.enabled == Set(Gesture.allCases))
        #expect(decoded.frames.allSatisfy { $0.decision.events.isEmpty })
    }

    /// Запись не растёт бесконечно.
    @Test func recorderLimit() {
        var recorder = GestureRecorder(configuration: GestureConfiguration())
        let step = GestureStep(time: 0)
        for time in [0, GestureRecorder.maximumDuration, GestureRecorder.maximumDuration + 1] {
            recorder.append(HandsObservation(time: time, hands: [], body: nil, aspect: 1), step: step)
        }
        #expect(recorder.isFull)
        #expect(recorder.recording.frames.count == 2)
    }

    /// Что должно сработать на известных записях владельца 22.12 (по порядку).
    static let expectedOnRecordings: [String: [String]] = [
        // 👍, ✌️ и счёт одной и двумя руками; «2» показан как ✌️, «9» держали 0,2 с. Первый ✌️ держали 3 с:
        // один раз, хотя на кадр он мигал в «1».
        "gestures-20261222-102314.json": ["👍", "👍", "👍", "✌️", "1", "✌️", "3", "4", "5", "6", "7", "8", "10"],
        // Разговор: ничего.
        "gestures-20261222-102801.json": [],
        // Попытки поднять руку (жест убран) дают «4», сердечко — три раза.
        "gestures-20261222-102920.json": ["4", "4", "🫶", "🫶", "🫶"],
        // Счёт двумя руками 5…10.
        "gestures-20261222-120838.json": ["5", "6", "7", "8", "9", "10"],
        // Тройка тыльной стороной не вынесена вперёд — не срабатывает; тройка ладонью — «3»; раскрытая ладонь
        // 1,5 с — «4»; счёт тыльной стороной — «2» и «3» (у тройки через кадр терялась точка безымянного).
        "gestures-20261222-124947.json": ["3", "4", "2", "3"],
        // Свайпы влево, вправо, влево, вправо; последний Vision потерял сразу (рука пропала посреди кадра) —
        // не засчитан. «1» — рисование (во время рисования жесты молчат), потом кулак-ластик.
        "gestures-20261222-152823.json": ["⬅️", "➡️", "⬅️", "1"],
        // Шесть хлопков с микрофоном, около 10 кадров в секунду: на кадре касания Vision теряет руки — хлопки по
        // звуку. Четвёртый и шестой — в паузе 1,5 с после прошлого. Руки, разведённые между хлопками, свайпа не дают;
        // рука перед намеренным свайпом ⬅️ наклонена на 64° от вертикали — не «4».
        "gestures-20261222-161712.json": ["👏", "👏", "👏", "👏", "⬅️"],
        // Ладонь вверх на разной высоте; предмет прилипает к руке и держится, пока рука в зоне, — второй заход
        // (рука не уходила) идёт с тем же предметом. Лежащая ладонь — не «4».
        "gestures-20261222-165341.json": ["🫴", "🫴", "🫴"],
        // Ладонь вверх в разных поворотах и на разной высоте, часто на ходу. Короткие заходы (ясной ладони меньше
        // 0,4 с до того, как Vision теряет руку) не засчитаны. Предмет с первого захода (3,6 с) держится до 12,7 с:
        // заход на 7,6 с идёт с ним.
        "gestures-20261222-170337.json": ["🫴", "🫴", "🫴"],
        // Ладонь вверх высоко (4,9 с) и удобно низко (14,1 и 21,6 с — Vision называет руку не той). Записи
        // до глубины точек ладони: решает кадр. На 16,7 с рука сжалась — предмет раздавлен.
        "gestures-20261222-173037.json": ["🫴", "🫴", "🫴"],
        // Предмет на ладони целиком (сборка 17:50): появляется, держится до конца захода, второй раздавлен кулаком.
        "gestures-20261222-182228.json": ["🫴", "🫴", "🫴"],
    ]

    /// Запись со стиранием: кулак-ластик включался (на 15:28 — после первого свайпа и при стирании).
    static let erasing = "gestures-20261222-152823.json"

    /// Запись предмета на ладони: появление, держится до конца захода, уничтожение кулаком.
    static let carrying = "gestures-20261222-182228.json"

    /// Запись обычного разговора: при рисовании кулак у тела не должен стирать.
    static let conversation = "gestures-20261222-102801.json"

    /// Прогон по записям владельца с текущими порогами по умолчанию (не с теми, что были при записи):
    /// срабатывания и отказы по каждой записи (в лог и /tmp); на известных записях — ожидаемые срабатывания.
    @Test(.enabled(if: !GestureReplayTests.recordings.isEmpty, "нужен путь к записям жестов"))
    func ownerRecordings() throws {
        var report = ""
        for url in Self.recordings {
            let recording = try GestureRecording.decode(try Data(contentsOf: url))
            let result = GestureReplay.run(recording, configuration: GestureConfiguration())
            report += GestureReplay.text(result, title: url.lastPathComponent)
            report += "\n"
            if let expected = Self.expectedOnRecordings[url.lastPathComponent] {
                #expect(result.events.map(\.candidate.label) == expected, "\(url.lastPathComponent)")
            }
            if url.lastPathComponent == Self.conversation {
                #expect(result.erases == 0)
            }
            if url.lastPathComponent == Self.carrying {
                // Предмет держится до конца захода (рука ушла после 6,2 с), второй раздавлен кулаком на 15,4 с.
                let spans = result.carried.map { (start: $0.start - result.start, end: $0.end - result.start, $0.crushed) }
                #expect(spans.count == 3)
                #expect(spans.first.map { $0.end > 6.9 && !$0.2 } == true)
                #expect(spans.count > 1 && spans[1].2 && abs(spans[1].end - 15.4) < 0.2)
            }
            if url.lastPathComponent == Self.erasing {
                #expect(result.erases >= 1 && result.penStrokes >= 1)
            }
        }
        print(report)
        try report.write(toFile: "/tmp/zorko-gestures-report.txt", atomically: true, encoding: .utf8)
    }
}
