import Foundation
import Observation
import ZorkoCore
import ZvonkoOutput
import ZvonkoProcessing

/// «Проверить звук» в окне «Звук»: запись того, что уходит в звонок (после всей обработки и смены голоса),
/// до `SoundCheckRecorder.maxDuration` с обратным отсчётом, затем сразу проигрывание в вывод Mac по умолчанию.
/// Запись только в памяти, на диск не попадает.
@MainActor @Observable
public final class SoundCheck {
    public enum State: Equatable, Sendable {
        case idle
        /// Сколько секунд осталось.
        case recording(remaining: TimeInterval)
        case playing
        case finished
        case failed(String)
    }

    public static let pollInterval: Duration = .milliseconds(100)
    public static let noSoundMessage = "Звука нет: микрофон не работает или не выбран"
    public static let playbackFailedMessage = "Не получилось проиграть запись"

    public private(set) var state = State.idle
    /// Обойдённые звенья цепочки (Debug: A/B краёв слов на «Проверить звук»). Не сохраняются между запусками,
    /// в запись для разбора попадают.
    public var bypass: Set<AudioStage> = [] {
        didSet {
            pipeline.bypass = bypass
        }
    }

    @ObservationIgnored private let pipeline: AudioPipeline
    @ObservationIgnored private let player: any SoundCheckPlaying
    @ObservationIgnored private let recorder: SoundCheckRecorder
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Номер проигрывания: конец старого после «Стоп» или «Ещё раз» не трогает новое.
    @ObservationIgnored private var generation = 0
    /// Последняя запись того, что ушло в звонок (для «Сохранить для разбора»).
    @ObservationIgnored private var lastCall: [Float] = []
    /// Идёт проверка для разбора: после записи не проигрываем (12 с себя слушать незачем).
    @ObservationIgnored private var isAnalysis = false

    public init(pipeline: AudioPipeline, player: any SoundCheckPlaying,
                recorder: SoundCheckRecorder = SoundCheckRecorder()) {
        self.pipeline = pipeline
        self.player = player
        self.recorder = recorder
    }

    public var maxDuration: TimeInterval { Double(recorder.capacity) / AudioSinkFormat.sampleRate }

    public var isBusy: Bool {
        switch state {
        case .recording, .playing:
            true
        case .idle, .finished, .failed:
            false
        }
    }

    /// Длительность проверки для разбора помех: тишина, речь, тишина.
    public static let analysisDuration: TimeInterval = 12

    /// «Проверить звук» и «Ещё раз». `forAnalysis` — дольше (`analysisDuration`) и с сырым входом и следом
    /// обработки, чтобы потом «Сохранить для разбора».
    public func start(forAnalysis: Bool = false) {
        reset()
        isAnalysis = forAnalysis
        recorder.start(maxDuration: forAnalysis ? Self.analysisDuration : SoundCheckRecorder.maxDuration,
                       debug: forAnalysis)
        pipeline.recorder = recorder
        state = .recording(remaining: maxDuration)
        let started = ContinuousClock.now
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard let self, !Task.isCancelled else {
                    return
                }
                let elapsed = started.duration(to: .now).seconds
                if recorder.isFull || elapsed >= maxDuration {
                    finishRecording()
                    return
                }
                state = .recording(remaining: max(0, maxDuration - elapsed))
            }
        }
    }

    /// «Стоп»: при записи — закончить раньше и проиграть, при проигрывании — замолчать.
    public func stop() {
        switch state {
        case .recording:
            finishRecording()
        case .playing:
            generation += 1
            player.stop()
            state = .finished
        case .idle, .finished, .failed:
            break
        }
    }

    /// Последняя проверка была в режиме разбора и её можно сохранить.
    public var canSaveForAnalysis: Bool {
        !isBusy && !lastCall.isEmpty && recorder.lastDebug != nil
    }

    /// Каталог для записей разбора. Только локально: файлы не уходят никуда сами.
    public static let analysisDirectory = URL(fileURLWithPath: "/tmp/zorko-audio-debug", isDirectory: true)

    /// Сохранить последнюю проверку для разбора: сырой вход (`raw-input.wav`, как дал источник — у Kinect
    /// 4 канала 16 кГц), то, что ушло в звонок (`call.wav`, моно 48 кГц), и `trace.json` (настройки, след
    /// обработки по кускам). Возвращает папку записи.
    public func saveForAnalysis(in directory: URL = SoundCheck.analysisDirectory, now: Date = Date()) throws -> URL {
        guard let debug = recorder.lastDebug, !lastCall.isEmpty else {
            throw CocoaError(.fileNoSuchFile)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let folder = directory.appendingPathComponent(formatter.string(from: now), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try DebugWAV.data(debug.raw, channels: max(debug.rawChannels, 1), sampleRate: debug.rawSampleRate)
            .write(to: folder.appendingPathComponent("raw-input.wav"))
        try DebugWAV.data(lastCall, channels: 1, sampleRate: AudioSinkFormat.sampleRate)
            .write(to: folder.appendingPathComponent("call.wav"))
        let report = AnalysisReport(settings: pipeline.settings, rawChannels: debug.rawChannels,
                                    rawSampleRate: debug.rawSampleRate, callSampleRate: AudioSinkFormat.sampleRate,
                                    trace: debug.trace, bypass: pipeline.bypass.map(\.rawValue).sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: folder.appendingPathComponent("trace.json"))
        return folder
    }

    /// Окно закрыли или звук выключили.
    public func cancel() {
        reset()
        state = .idle
    }
}

/// Что пишется в `trace.json`.
struct AnalysisReport: Codable {
    var settings: AudioProcessingSettings
    var rawChannels: Int
    var rawSampleRate: Double
    var callSampleRate: Double
    var trace: [SoundCheckRecorder.TraceEntry]
    /// Обойдённые звенья (Debug).
    var bypass: [String] = []
}

/// WAV с отсчётами Float32 (IEEE float), каналы чередуются.
enum DebugWAV {
    static func data(_ samples: [Float], channels: Int, sampleRate: Double) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytes = samples.count * 4
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(3)) // IEEE float
        append(UInt16(channels))
        append(UInt32(sampleRate))
        append(UInt32(Int(sampleRate) * channels * 4))
        append(UInt16(channels * 4))
        append(UInt16(32))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(bytes))
        samples.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }
}

// MARK: - Private

private extension SoundCheck {
    func reset() {
        task?.cancel()
        task = nil
        pipeline.recorder = nil
        recorder.stop()
        generation += 1
        player.stop()
    }

    func finishRecording() {
        task?.cancel()
        task = nil
        pipeline.recorder = nil
        let samples = recorder.stop()
        lastCall = samples
        guard !samples.isEmpty else {
            state = .failed(Self.noSoundMessage)
            return
        }
        guard !isAnalysis else {
            state = .finished
            return
        }
        generation += 1
        let current = generation
        do {
            try player.play(samples) { [weak self] in
                Task { @MainActor in self?.playbackFinished(current) }
            }
            state = .playing
        } catch {
            state = .failed(Self.playbackFailedMessage)
        }
    }

    func playbackFinished(_ finished: Int) {
        guard finished == generation, state == .playing else {
            return
        }
        state = .finished
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
