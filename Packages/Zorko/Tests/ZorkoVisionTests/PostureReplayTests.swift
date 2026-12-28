import Foundation
import Testing
@testable import ZorkoVision

/// «Запись позы для разбора» и офлайн-прогон. По записям владельца — только если путь к ним задан
/// (`TEST_RUNNER_ZORKO_POSTURE_RECORDINGS=/путь/a.json:/путь/папка xcodebuild … test`): в репозиторий они не попадают.
@Suite(.timeLimit(.minutes(1))) struct PostureReplayTests {
    static let recordings: [URL] = (ProcessInfo.processInfo.environment["ZORKO_POSTURE_RECORDINGS"] ?? "")
        .split(separator: ":").flatMap { path -> [URL] in
            let url = URL(fileURLWithPath: String(path))
            let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [url]
            return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        }

    static let straight = PosturePosition.face(center: 0.6, size: 0.3)
    static let slouch = PosturePosition.face(center: 0.55, size: 0.34)

    /// Отрезки по порядку: что отметил человек, где голова, сколько секунд.
    func recording(_ parts: [(label: PostureRecording.Label, position: PosturePosition?, seconds: Int)]) -> PostureRecording {
        var result = PostureRecording(created: Date(timeIntervalSince1970: 0), sensitivity: .medium,
                                      reference: PostureReference(position: Self.straight, created: Date(timeIntervalSince1970: 0)))
        var time: TimeInterval = 50
        for part in parts {
            for _ in 0 ..< part.seconds * 2 {
                result.append(.init(time: time, position: part.position, label: part.label, state: .good))
                time += 0.5
            }
        }
        return result
    }

    @Test func roundTrip() throws {
        let original = recording([(.straight, Self.straight, 2), (.slouching, nil, 1)])
        #expect(try PostureRecording.decode(try original.encoded()) == original)
    }

    /// Ровно, сутулюсь, ровно по минуте: сутулость замечена вовремя, ложных нет.
    @Test func goodRecording() {
        let report = PostureReplay.run(recording([(.straight, Self.straight, 60), (.slouching, Self.slouch, 60),
                                                  (.straight, Self.straight, 60)]))
        #expect(report.accuracy > 0.95)
        #expect(report.slouches.count == 1)
        #expect((report.slouches.first?.delay ?? 99) <= 33)
        #expect(report.falseAlerts == 0)
        #expect(abs(report.straightTime - 120) < 2)
        #expect(PostureReplay.text(report, title: "синтетика").contains("ложных 0"))
    }

    /// Промахи видны: сутулость не замечена, ложная тревога, головы не видно.
    @Test func badRecording() {
        let missed = PostureReplay.run(recording([(.slouching, Self.straight, 60)]))
        #expect(missed.slouches.first?.delay == nil)
        #expect(missed.accuracy < 0.6)
        let falseAlarm = PostureReplay.run(recording([(.straight, Self.slouch, 60)]))
        #expect(falseAlarm.falseAlerts == 1)
        let hidden = PostureReplay.run(recording([(.straight, Self.straight, 10), (.straight, nil, 30)]))
        #expect(hidden.notVisible > 40)
        #expect(hidden.accuracy < 0.5)
    }

    /// Запись не растёт бесконечно.
    @Test func durationLimit() {
        var result = recording([])
        for time in [0, PostureRecording.maximumDuration, PostureRecording.maximumDuration + 1] {
            result.append(.init(time: time, position: nil, label: .straight, state: .notVisible))
        }
        #expect(result.frames.count == 2)
    }

    /// Цели этапа на записях владельца: верно ≥ 90 % времени, сутулость замечена не позже 40 с, ложных нет.
    @Test(.enabled(if: !PostureReplayTests.recordings.isEmpty, "нужен путь к записям позы"))
    func ownerRecordings() throws {
        for url in Self.recordings {
            let recording = try PostureRecording.decode(try Data(contentsOf: url))
            for sensitivity in PostureSensitivity.allCases {
                print(PostureReplay.text(PostureReplay.run(recording, sensitivity: sensitivity),
                                         title: "\(url.lastPathComponent), \(sensitivity.rawValue)"))
            }
            let report = PostureReplay.run(recording, sensitivity: .medium)
            #expect(report.accuracy >= 0.9, "\(url.lastPathComponent)")
            #expect(report.falseAlerts == 0, "\(url.lastPathComponent)")
            for slouch in report.slouches where slouch.duration >= 40 {
                #expect((slouch.delay ?? .infinity) <= 40, "\(url.lastPathComponent)")
            }
        }
    }
}
