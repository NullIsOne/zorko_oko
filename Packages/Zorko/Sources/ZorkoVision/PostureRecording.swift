import Foundation

/// «Запись позы для разбора»: только числа — положение головы, решение оценки и разметка человека «сижу ровно /
/// сутулюсь». Видео и имени камеры в записи нет.
public struct PostureRecording: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// Предел записи, с: забытая запись не съест память.
    public static let maximumDuration: TimeInterval = 30 * 60

    /// Как человек сидит на самом деле — отмечает сам, с клавиши.
    public enum Label: String, Codable, Sendable {
        case straight
        case slouching
    }

    public struct Frame: Codable, Sendable, Equatable {
        public var time: TimeInterval
        /// nil — головы не видно.
        public var position: PosturePosition?
        public var label: Label
        /// Что решила оценка вживую.
        public var state: PostureState

        public init(time: TimeInterval, position: PosturePosition?, label: Label, state: PostureState) {
            self.time = time
            self.position = position
            self.label = label
            self.state = state
        }
    }

    public var version = Self.currentVersion
    public var created: Date
    public var sensitivity: PostureSensitivity
    public var reference: PostureReference
    public private(set) var frames: [Frame] = []

    public init(created: Date = Date(), sensitivity: PostureSensitivity, reference: PostureReference) {
        self.created = created
        self.sensitivity = sensitivity
        self.reference = reference
    }

    public var duration: TimeInterval {
        guard let first = frames.first, let last = frames.last else {
            return 0
        }
        return last.time - first.time
    }

    public mutating func append(_ frame: Frame) {
        if duration < Self.maximumDuration {
            frames.append(frame)
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> PostureRecording {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PostureRecording.self, from: data)
    }
}

/// Прогон записи через `PostureEvaluator`: сколько времени состояние было верным и как быстро замечена сутулость.
public enum PostureReplay {
    /// Отрезок, который человек отметил как «сутулюсь».
    public struct Slouch: Equatable, Sendable {
        public var duration: TimeInterval
        /// От начала отрезка до плохого состояния; nil — не замечена.
        public var delay: TimeInterval?
    }

    public struct Report: Equatable, Sendable {
        public var frames = 0
        /// Состояние совпало с ожидаемым: плохая поза — через `badAfter` после отметки, хорошая — через `goodAfter`.
        public var correct = 0
        /// Головы не видно (это тоже неверное состояние).
        public var notVisible = 0
        public var slouches: [Slouch] = []
        /// Плохое состояние началось, когда человек сидел ровно.
        public var falseAlerts = 0
        /// Сколько человек сидел ровно, с.
        public var straightTime: TimeInterval = 0

        public var accuracy: Double { frames == 0 ? 0 : Double(correct) / Double(frames) }
    }

    /// `sensitivity` — nil: та, что была при записи.
    public static func run(_ recording: PostureRecording, sensitivity: PostureSensitivity? = nil) -> Report {
        var evaluator = PostureEvaluator(sensitivity: sensitivity ?? recording.sensitivity)
        var report = Report()
        var expected = PostureState.good
        var state = PostureState.noReference
        var label: PostureRecording.Label?
        var labelSince: TimeInterval = 0
        var previousTime: TimeInterval?
        for frame in recording.frames {
            if frame.label != label {
                label = frame.label
                labelSince = frame.time
                if frame.label == .slouching {
                    report.slouches.append(Slouch(duration: 0, delay: nil))
                }
            }
            let elapsed = frame.time - labelSince
            let sample = frame.position.map { PostureSample(time: frame.time, source: .kinect, position: $0) }
            let new = evaluator.update(sample, reference: recording.reference, time: frame.time).state
            switch frame.label {
            case .straight:
                expected = elapsed >= PostureEvaluator.goodAfter ? .good : expected
                report.straightTime += previousTime.map { frame.time - $0 } ?? 0
                if new == .bad, state != .bad {
                    report.falseAlerts += 1
                }
            case .slouching:
                expected = elapsed >= PostureEvaluator.badAfter ? .bad : expected
                let last = report.slouches.count - 1
                report.slouches[last].duration = elapsed
                if new == .bad, report.slouches[last].delay == nil {
                    report.slouches[last].delay = elapsed
                }
            }
            report.frames += 1
            report.correct += new == expected ? 1 : 0
            report.notVisible += new == .notVisible ? 1 : 0
            state = new
            previousTime = frame.time
        }
        return report
    }

    public static func text(_ report: Report, title: String) -> String {
        let delays = report.slouches.map { slouch in
            slouch.delay.map { String(format: "%.0f с", $0) } ?? String(format: "не замечена (длилась %.0f с)", slouch.duration)
        }
        return String(format: "%@: верно %.0f%%, не видно %.0f%%, ложных %d за %.1f мин ровно, сутулость замечена через: %@",
                      title, report.accuracy * 100,
                      report.frames == 0 ? 0 : Double(report.notVisible) / Double(report.frames) * 100,
                      report.falseAlerts, report.straightTime / 60, delays.isEmpty ? "—" : delays.joined(separator: ", "))
    }
}
