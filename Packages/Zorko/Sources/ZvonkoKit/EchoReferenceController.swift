import AppKit
import Foundation
import Observation
import os
import ZorkoCore
import ZvonkoInput
import ZvonkoProcessing

/// Опора для эхоподавления: запись системного звука (что играет из динамиков) идёт в конвейер, пока эхоподавление
/// включено. Сам звук Mac не трогаем; разрешение «Запись системного звука» macOS спрашивает при первом запуске tap.
@MainActor @Observable
public final class EchoReferenceController {
    public enum State: Sendable, Equatable {
        /// macOS старше 14.2: process tap нет, эхоподавления нет.
        case unavailable
        case off
        /// Tap запущен; `signal` — был ли звук из динамиков за последние секунды.
        case running(signal: Bool)
        case failed(String)
    }

    public static let settingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    public private(set) var state: State

    @ObservationIgnored private let makeSource: (() -> any EchoReferenceSource)?
    @ObservationIgnored private let pipeline: AudioPipeline
    @ObservationIgnored private var source: (any EchoReferenceSource)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let signal = SignalTracker()

    /// `makeSource` nil — tap недоступен (macOS < 14.2).
    public init(pipeline: AudioPipeline, makeSource: (() -> any EchoReferenceSource)?) {
        self.pipeline = pipeline
        self.makeSource = makeSource
        state = makeSource == nil ? .unavailable : .off
    }

    /// Настоящая запись системного звука, если macOS её умеет.
    public static var liveSourceFactory: (() -> any EchoReferenceSource)? {
        if #available(macOS 14.2, *) {
            return { SystemAudioTap() }
        }
        return nil
    }

    /// Звук громче этого — «есть сигнал».
    nonisolated static let signalThresholdDB: Float = -70
    nonisolated static let signalWindow: TimeInterval = 5

    /// Включить или выключить по настройке эхоподавления.
    public func setEnabled(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    public func start() {
        guard let makeSource, source == nil else {
            return
        }
        let newSource = makeSource()
        let pipeline = self.pipeline
        let signal = self.signal
        do {
            try newSource.start { chunk in
                pipeline.pushReference(chunk)
                if AudioLevelMeter.measure(chunk.samples).peakDB > Self.signalThresholdDB {
                    signal.mark()
                }
            }
            source = newSource
            state = .running(signal: false)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSignal() }
            }
        } catch {
            Self.log.error("echo reference failed: \(error.localizedDescription, privacy: .public)")
            state = .failed(error.localizedDescription)
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        source?.stop()
        source = nil
        if state != .unavailable {
            state = .off
        }
    }

    public var statusText: String {
        switch state {
        case .unavailable: "Нужна macOS 14.2 или новее — эхоподавления нет"
        case .off: "Выключено"
        case .running(signal: true): "Слышим звук из динамиков, эхо вычитается"
        case .running(signal: false): "Ждём звук из динамиков. Если эхо не убирается — проверьте разрешение"
        case .failed(let message): "Не удалось записать системный звук: \(message)"
        }
    }

    public func openSettings() {
        NSWorkspace.shared.open(Self.settingsURL)
    }
}

// MARK: - Private

private extension EchoReferenceController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    func refreshSignal() {
        guard case .running = state else {
            return
        }
        let heard = signal.heard(within: Self.signalWindow)
        if state != .running(signal: heard) {
            state = .running(signal: heard)
        }
    }
}

/// Когда последний раз в опоре был звук (пишется с потока опоры).
private final class SignalTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAt: TimeInterval = -.infinity

    func mark() {
        lock.withLock { lastAt = ProcessInfo.processInfo.systemUptime }
    }

    func heard(within window: TimeInterval) -> Bool {
        ProcessInfo.processInfo.systemUptime - lock.withLock { lastAt } < window
    }
}
