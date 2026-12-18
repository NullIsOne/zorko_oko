import Foundation

/// Куда уходит обработанный звук: свой виртуальный микрофон «Zvonko Microphone».
/// Протокол здесь, реализации — в ZvonkoOutput: конвейер из ZvonkoProcessing пишет в него, не зная о выводе.
public protocol AudioSink: AnyObject, Sendable {
    /// Устройство, которое выбирают в звонке.
    var deviceName: String { get }
    var isConnected: Bool { get }
    /// Подключиться к устройству, если его ещё нет или оно пропало. Вызывается периодически.
    @discardableResult
    func connectIfNeeded() -> Bool
    /// Моно 48 кГц (`AudioSinkFormat`). Вызывается на потоке конвейера, не блокирует.
    func write(_ samples: UnsafeBufferPointer<Float>)
    /// Слушает ли устройство звонок; nil — определить нельзя.
    var isListened: Bool? { get }
    var stats: AudioSinkStats { get }
    func disconnect()
}

/// Формат, в котором конвейер отдаёт звук выводу.
public enum AudioSinkFormat {
    public static let sampleRate: Double = 48000
}

/// Задержка и пропуски вывода для окна «Звук» и отчёта.
public struct AudioSinkStats: Sendable, Equatable {
    /// Сколько звука ждёт в буфере вывода, мс.
    public var bufferedMs: Double
    /// Буфер опустел, в звонок ушла тишина.
    public var underruns: Int
    /// Писатель обогнал вывод, старое выброшено.
    public var dropped: Int

    public init(bufferedMs: Double = 0, underruns: Int = 0, dropped: Int = 0) {
        self.bufferedMs = bufferedMs
        self.underruns = underruns
        self.dropped = dropped
    }
}
