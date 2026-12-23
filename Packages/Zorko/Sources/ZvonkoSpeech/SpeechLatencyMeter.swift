import Foundation

/// Задержка «конец слова → текст в кадре»: сколько звука уже подано распознавателю и когда. Время слов
/// у распознавателя — секунды от начала поданного звука, поэтому по числу сэмплов видно, в какой момент
/// звук с концом слова ушёл в распознавание.
public final class SpeechLatencyMeter: @unchecked Sendable {
    /// Сколько истории помнить, с.
    public static let memory: TimeInterval = 30

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    // Под `lock`: (секунда звука, когда подана), по возрастанию.
    private var marks: [(audio: TimeInterval, wall: TimeInterval)] = []
    private var samples = 0

    /// `clock` — время в секундах (как `systemUptime`); для тестов.
    public init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    /// Подан кусок звука (`SpeechAudioFormat`). С любого потока.
    public func noteAudio(count: Int) {
        let now = clock()
        lock.withLock {
            samples += count
            marks.append((Double(samples) / SpeechAudioFormat.sampleRate, now))
            if let first = marks.first, now - first.wall > Self.memory {
                marks.removeFirst(marks.count / 2)
            }
        }
    }

    /// Звук начат заново (распознавание перезапущено): время звука снова с нуля.
    public func reset() {
        lock.withLock {
            marks = []
            samples = 0
        }
    }

    /// Задержка обновления, с: от подачи конца последнего слова (или конца распознанного звука) до сейчас;
    /// nil — такой звук уже забыт или ещё не подан.
    public func latency(of update: TranscriptUpdate) -> TimeInterval? {
        let end = update.words.last?.end ?? update.audioEnd
        let now = clock()
        return lock.withLock {
            guard let mark = marks.first(where: { $0.audio >= end - 1e-6 }) else {
                return nil
            }
            return max(0, now - mark.wall)
        }
    }
}
