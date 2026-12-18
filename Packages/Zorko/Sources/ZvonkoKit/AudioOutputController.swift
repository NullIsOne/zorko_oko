import Foundation
import Observation
import os
import ZorkoCore
import ZvonkoOutput
import ZvonkoProcessing

/// Вывод звука в звонок — в свой виртуальный микрофон «Zvonko Microphone». Раз в секунду подключает вывод, если
/// устройство появилось (плагин поставили, coreaudiod перезапустился), и обновляет состояние для панели и окна «Звук».
@MainActor @Observable
public final class AudioOutputController {
    public private(set) var status: AudioOutputStatus
    public private(set) var stats = AudioSinkStats()

    /// Слушает ли звонок наш микрофон (для индикатора записи); на главном потоке.
    @ObservationIgnored public var onListenedChange: ((Bool?) -> Void)?

    @ObservationIgnored private let pipeline: AudioPipeline
    @ObservationIgnored private let makeSink: () -> any AudioSink
    @ObservationIgnored private let deviceExists: (String) -> Bool
    @ObservationIgnored private let tickInterval: TimeInterval
    @ObservationIgnored private var sink: (any AudioSink)?
    @ObservationIgnored private var timer: Timer?

    /// `makeSink` и `deviceExists` подменяются в тестах.
    public init(pipeline: AudioPipeline,
                makeSink: @escaping () -> any AudioSink = { DeviceAudioSink.zvonkoMicrophone() },
                deviceExists: @escaping (String) -> Bool = { AudioHAL.deviceID(forUID: $0) != nil },
                tickInterval: TimeInterval = 1) {
        self.pipeline = pipeline
        self.makeSink = makeSink
        self.deviceExists = deviceExists
        self.tickInterval = tickInterval
        self.status = AudioOutputStatus(state: .missing)
    }

    public func start() {
        replaceSink()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    public func shutdown() {
        timer?.invalidate()
        timer = nil
        pipeline.sink = nil
        sink?.disconnect()
        sink = nil
    }

    /// Подключить вывод, если можно, и обновить состояние.
    public func tick() {
        guard let sink else {
            return
        }
        let exists = deviceExists(ZvonkoIdentity.feedUID)
        let connected = exists && sink.connectIfNeeded()
        let newStatus = AudioOutputStatus.evaluate(deviceExists: exists, connected: connected,
                                                   listened: connected ? sink.isListened : nil)
        if newStatus != status {
            if newStatus.listened != status.listened {
                onListenedChange?(newStatus.listened)
            }
            status = newStatus
        }
        let newStats = sink.stats
        if newStats != stats {
            stats = newStats
        }
    }

    /// «Задержка вывода 15 мс · пропусков 0» для окна «Звук».
    public var statsText: String {
        guard status.isSending else {
            return "—"
        }
        return String(format: "буфер %.0f мс · пропусков %d · сбросов %d", stats.bufferedMs, stats.underruns, stats.dropped)
    }
}

// MARK: - Private

private extension AudioOutputController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    func replaceSink() {
        pipeline.sink = nil
        sink?.disconnect()
        let newSink = makeSink()
        sink = newSink
        pipeline.sink = newSink
        status = AudioOutputStatus(state: .missing)
        tick()
    }
}
