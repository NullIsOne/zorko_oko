import Foundation
import ZorkoCore

/// «Запись жестов для разбора»: только числа — позы рук и опорные точки тела как их дал Vision (до сглаживания),
/// глубина рук и тела и решения распознавателя. Видео не пишется. По записи офлайн-прогон (`GestureReplay`)
/// считает срабатывания и отказы с другими порогами.
public struct GestureRecording: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    /// Решения распознавателя на кадре — как было вживую. Читаются с пропусками: решения о жестах, которых
    /// больше нет (поднятая рука в записях до 22.12), выпадают, а не ломают запись.
    public struct Decision: Codable, Sendable, Equatable {
        public var pose: GestureCandidate?
        public var candidate: GestureCandidate?
        public var holdProgress: Double
        public var block: GestureBlock?
        public var events: [GestureEvent]
        public var rejections: [GestureRejection]

        public init(_ step: GestureStep) {
            pose = step.pose
            candidate = step.candidate
            holdProgress = step.holdProgress
            block = step.block
            events = step.events
            rejections = step.rejections
        }

        enum CodingKeys: String, CodingKey {
            case pose, candidate, holdProgress, block, events, rejections
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pose = try? container.decodeIfPresent(GestureCandidate.self, forKey: .pose)
            candidate = try? container.decodeIfPresent(GestureCandidate.self, forKey: .candidate)
            holdProgress = try container.decodeIfPresent(Double.self, forKey: .holdProgress) ?? 0
            block = try? container.decodeIfPresent(GestureBlock.self, forKey: .block)
            events = (try container.decodeIfPresent([Lossy<GestureEvent>].self, forKey: .events) ?? []).compactMap(\.value)
            rejections = (try container.decodeIfPresent([Lossy<GestureRejection>].self, forKey: .rejections) ?? [])
                .compactMap(\.value)
        }
    }

    public struct Frame: Codable, Sendable, Equatable {
        public var observation: HandsObservation
        public var decision: Decision

        public init(observation: HandsObservation, decision: Decision) {
            self.observation = observation
            self.decision = decision
        }
    }

    public var version = Self.currentVersion
    public var created: Date
    /// Пороги, с которыми распознавал живой распознаватель.
    public var configuration: GestureConfiguration
    public var frames: [Frame] = []

    public init(created: Date = Date(), configuration: GestureConfiguration) {
        self.created = created
        self.configuration = configuration
    }

    /// Длительность записи, с.
    public var duration: Double {
        guard let first = frames.first, let last = frames.last else {
            return 0
        }
        return last.observation.time - first.observation.time
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> GestureRecording {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GestureRecording.self, from: data)
    }
}

/// Копит кадры записи; не больше `maximumDuration`, чтобы забытая запись не съела память.
public struct GestureRecorder: Sendable {
    /// Предел записи, с.
    public static let maximumDuration: Double = 15 * 60

    public private(set) var recording: GestureRecording

    public init(configuration: GestureConfiguration, created: Date = Date()) {
        recording = GestureRecording(created: created, configuration: configuration)
    }

    /// Записано до предела: дальше кадры не добавляются.
    public var isFull: Bool { recording.duration >= Self.maximumDuration }

    public mutating func append(_ observation: HandsObservation, step: GestureStep) {
        guard !isFull else {
            return
        }
        recording.frames.append(.init(observation: observation, decision: .init(step)))
    }
}

/// Элемент массива, который не прочитался, — nil вместо ошибки всего массива.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
