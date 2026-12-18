import Foundation
import ZorkoCore

/// Запись для «Проверить звук»: то, что уходит в звонок, — после всей обработки и смены голоса, моно 48 кГц.
/// Только в памяти, не дольше `maxDuration`; лишнее отбрасывается. Пишет поток конвейера, читает главный.
///
/// Режим разбора (`debug`): дополнительно сырой вход источника как есть (у Kinect — 4 канала 16 кГц, до всякой
/// обработки) и след обработки по кускам (уровни, усиление, VAD, шумовой пол) — чтобы найти, откуда помеха.
public final class SoundCheckRecorder: @unchecked Sendable {
    public static let maxDuration: TimeInterval = 5

    /// Строка следа обработки: один кусок источника.
    public struct TraceEntry: Codable, Sendable, Equatable {
        /// Секунды от начала записи (по выходу 48 кГц).
        public var time: Double
        public var inputDB: Float
        public var inputPeakDB: Float
        /// После шумоподавления и усиления, до смены голоса.
        public var outputDB: Float
        public var farField: Bool
        /// Усиление нормализатора перед RNNoise (дальний микрофон), dB.
        public var normalizerGainDB: Float
        public var agcGainDB: Float
        public var agcNoiseFloorDB: Float
        /// VAD RNNoise; nil — шумоподавление выключено.
        public var voiceProbability: Float?

        public init(time: Double, inputDB: Float, inputPeakDB: Float, outputDB: Float, farField: Bool,
                    normalizerGainDB: Float, agcGainDB: Float, agcNoiseFloorDB: Float, voiceProbability: Float?) {
            self.time = time
            self.inputDB = inputDB
            self.inputPeakDB = inputPeakDB
            self.outputDB = outputDB
            self.farField = farField
            self.normalizerGainDB = normalizerGainDB
            self.agcGainDB = agcGainDB
            self.agcNoiseFloorDB = agcNoiseFloorDB
            self.voiceProbability = voiceProbability
        }
    }

    /// Запись для разбора: сырой вход (каналы чередуются) и след.
    public struct DebugRecording: Sendable {
        public var raw: [Float]
        public var rawChannels: Int
        public var rawSampleRate: Double
        public var trace: [TraceEntry]
    }

    private let lock = NSLock()
    private var lockedCapacity: Int
    private var lockedSamples: [Float] = []
    private var lockedRecording = false
    // Запись для разбора копится в отдельных массивах (на месте, без копий на каждом куске).
    private var lockedDebugging = false
    private var lockedRaw: [Float] = []
    private var lockedRawChannels = 0
    private var lockedRawRate = 0.0
    private var lockedTrace: [TraceEntry] = []
    private var lockedLastDebug: DebugRecording?

    public init(maxDuration: TimeInterval = SoundCheckRecorder.maxDuration) {
        lockedCapacity = Int(maxDuration * AudioSinkFormat.sampleRate)
    }

    /// Сколько отсчётов 48 кГц влезает в текущую запись.
    public var capacity: Int { lock.withLock { lockedCapacity } }

    /// Начать запись заново. `maxDuration` nil — как задано при создании; `debug` — копить сырой вход и след.
    public func start(maxDuration: TimeInterval? = nil, debug: Bool = false) {
        lock.withLock {
            if let maxDuration {
                lockedCapacity = Int(maxDuration * AudioSinkFormat.sampleRate)
            }
            lockedSamples = []
            lockedSamples.reserveCapacity(lockedCapacity)
            lockedRecording = true
            lockedDebugging = debug
            lockedLastDebug = nil
            lockedRaw = []
            lockedRawChannels = 0
            lockedRawRate = 0
            lockedTrace = []
        }
    }

    /// Закончить и забрать запись. Запись для разбора остаётся в `lastDebug` до следующего `start`.
    @discardableResult
    public func stop() -> [Float] {
        lock.withLock {
            lockedRecording = false
            let samples = lockedSamples
            lockedSamples = []
            if lockedDebugging {
                lockedLastDebug = DebugRecording(raw: lockedRaw, rawChannels: lockedRawChannels,
                                                 rawSampleRate: lockedRawRate, trace: lockedTrace)
                lockedRaw = []
                lockedTrace = []
            }
            lockedDebugging = false
            return samples
        }
    }

    public var isRecording: Bool { lock.withLock { lockedRecording } }

    /// Идёт запись в режиме разбора — конвейеру стоит собирать след.
    public var isDebugging: Bool { lock.withLock { lockedRecording && lockedDebugging } }

    /// Последняя законченная запись для разбора.
    public var lastDebug: DebugRecording? { lock.withLock { lockedLastDebug } }

    /// Набрано `maxDuration`.
    public var isFull: Bool { lock.withLock { lockedSamples.count >= lockedCapacity } }

    public var duration: TimeInterval {
        lock.withLock { Double(lockedSamples.count) / AudioSinkFormat.sampleRate }
    }

    /// С потока конвейера.
    public func append(_ samples: UnsafeBufferPointer<Float>) {
        lock.withLock {
            guard lockedRecording else {
                return
            }
            let room = lockedCapacity - lockedSamples.count
            if room > 0 {
                lockedSamples.append(contentsOf: samples.prefix(room))
            }
        }
    }

    /// С потока конвейера, до обработки: сырой кусок источника и строка следа. Кусок другого формата (сменили
    /// источник посреди записи) пропускается.
    public func appendDebug(raw chunk: AudioChunk, trace: TraceEntry) {
        lock.withLock {
            guard lockedRecording, lockedDebugging, lockedSamples.count < lockedCapacity else {
                return
            }
            if lockedRawChannels == 0 {
                lockedRawChannels = chunk.channelCount
                lockedRawRate = chunk.sampleRate
            }
            if lockedRawChannels == chunk.channelCount, lockedRawRate == chunk.sampleRate {
                lockedRaw.append(contentsOf: chunk.samples)
            }
            lockedTrace.append(trace)
        }
    }
}
