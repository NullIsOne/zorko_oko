import CLibFreenect
import Foundation
import os
import ZorkoCore
import ZorkoKinectDevice
import ZvonkoInput

private let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "kinect-audio")

/// Микрофоны Kinect как источник звука: 4 канала, 16 кГц, Int32 через libfreenect (путь «б» из 0.0:
/// macOS не видит Kinect как микрофон). Float32 и 48 кГц делает конвейер, 4 канала пока сводятся в моно
/// (луч — шаг 6).
///
/// Устройство общее с видео (`KinectConnection`): звук не открывает Kinect второй раз и не роняет картинку.
/// Если аудиочасть не захватилась (Chrome держит Kinect, нет прошивки `audios.bin`), соединение переоткрывает
/// Kinect с повторами. Колбэк libfreenect приходит на потоке Kinect пачками примерно раз в 200–260 мс: здесь только
/// перевод в Float32 в заранее выделенный буфер и запись в джиттер-буфер (`AudioPacer`). Таймер на своём потоке
/// забирает оттуда ровные куски по 10 мс в реальном темпе 16 кГц и отдаёт конвейеру — обработка звука
/// не задерживает видео, а вывод в микрофон не захлёбывается пачками.
public final class KinectAudioSource: AudioSource, KinectClient, @unchecked Sendable {
    public static let deviceName = "Kinect (4 микрофона)"
    /// Нет звука столько секунд при запущенном потоке — перезапуск звука; после `maxAudioRestarts` — всего Kinect.
    static let stallTimeout: TimeInterval = 2
    static let maxAudioRestarts = 3
    static let statsInterval: TimeInterval = 10
    static let pullInterval: TimeInterval = 0.01

    public let connection: KinectConnection

    private let lock = NSLock()
    // Под `lock`.
    private var handler: AudioCaptureHandler?
    private var timer: DispatchSourceTimer?
    private var reportedRunning = false

    private let pacer = AudioPacer(channelCount: KinectAudioFormat.channelCount, sampleRate: KinectAudioFormat.sampleRate)
    private let pullQueue = DispatchQueue(label: "zvonko.kinect.audio", qos: .userInteractive)

    // Только на потоке Kinect.
    private var started = false
    private var startedAt: TimeInterval = 0
    private var lastAudioAt: TimeInterval?
    private var restarts = 0
    private var lastStatsAt: TimeInterval = 0
    private let scratchFrames = 8192
    private let scratch: UnsafeMutablePointer<Float>

    public init(connection: KinectConnection) {
        self.connection = connection
        scratch = .allocate(capacity: scratchFrames * KinectAudioFormat.channelCount)
    }

    deinit {
        connection.detach(self)
        timer?.cancel()
        scratch.deallocate()
    }

    // MARK: - AudioSource

    public func start(handler: AudioCaptureHandler) {
        pacer.reset()
        let timer = DispatchSource.makeTimerSource(queue: pullQueue)
        timer.schedule(deadline: .now() + Self.pullInterval, repeating: Self.pullInterval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.pull()
        }
        let old = lock.withLock { () -> DispatchSourceTimer? in
            defer {
                self.handler = handler
                self.timer = timer
                reportedRunning = false
            }
            return self.timer
        }
        old?.cancel()
        timer.resume()
        connection.attach(self)
    }

    public func stop() {
        connection.detach(self)
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            defer { self.timer = nil }
            return self.timer
        }
        timer?.cancel()
    }

    // MARK: - KinectClient (поток Kinect)

    public var subdevices: KinectSubdevices { .audio }

    public func kinectOpened(_ device: KinectOpenedDevice, connection _: KinectConnection) -> KinectSessionEnd? {
        guard device.hasAudio else {
            // Видео при этом может работать: соединение само переоткроет Kinect ради аудиочасти.
            log.notice("audio subdevice unavailable")
            emit(.failed("Микрофоны Kinect заняты или нет прошивки audios.bin — пробуем снова"))
            return nil
        }
        startAudio(device.device)
        return nil
    }

    public func kinectTick(_ device: KinectOpenedDevice, connection: KinectConnection, now: TimeInterval) -> KinectSessionEnd? {
        guard started else {
            return nil
        }
        if lastAudioAt != nil {
            connection.markData(now: now)
        }
        logStats(now: now)
        let policy = RetryPolicy(stallTimeout: Self.stallTimeout, startupTimeout: Self.stallTimeout + 1)
        guard policy.isStalled(now: now, startedAt: startedAt, lastFrameAt: lastAudioAt) else {
            return nil
        }
        restarts += 1
        log.notice("audio watchdog: no audio, restart \(self.restarts)")
        guard restarts <= Self.maxAudioRestarts else {
            return lastAudioAt != nil ? .lost : .failed
        }
        let count = restarts
        freenect_stop_audio(device.device)
        startAudio(device.device)
        restarts = count
        return nil
    }

    public func kinectClosing(_ device: KinectOpenedDevice) {
        if started {
            freenect_stop_audio(device.device)
            let stats = pacer.stats
            log.notice("""
            audio stopped: received \(stats.received), delivered \(stats.delivered), inserted \(stats.inserted), \
            dropped \(stats.dropped), reprimes \(stats.reprimes)
            """)
        }
        started = false
    }

    public func kinectStateChanged(_ state: CaptureState) {
        emit(state)
    }

    public func kinectAudio(_: OpaquePointer, frames: Int, mics: [UnsafeMutablePointer<Int32>]) {
        guard started, frames > 0 else {
            return
        }
        lastAudioAt = ProcessInfo.processInfo.systemUptime
        var offset = 0
        while offset < frames {
            let count = min(frames - offset, scratchFrames)
            KinectAudioFormat.interleave(mics.map { UnsafePointer($0 + offset) }, frames: count, into: scratch)
            pacer.write(scratch, frames: count)
            offset += count
        }
    }
}

// MARK: - Private

private extension KinectAudioSource {
    func emit(_ state: CaptureState) {
        let handler = lock.withLock { self.handler }
        handler?.state(state)
    }

    func startAudio(_ dev: OpaquePointer) {
        let status = freenect_start_audio(dev)
        log.notice("start audio -> \(status)")
        started = status >= 0
        startedAt = ProcessInfo.processInfo.systemUptime
        lastAudioAt = nil
        restarts = 0
        lastStatsAt = startedAt
        pacer.reset()
        lock.withLock { reportedRunning = false }
        if started {
            let handler = lock.withLock { self.handler }
            handler?.format(AudioInputFormat(deviceName: Self.deviceName, channelCount: KinectAudioFormat.channelCount,
                                             sampleRate: KinectAudioFormat.sampleRate))
        } else {
            emit(.failed("Звук Kinect не запустился"))
        }
    }

    /// Поток таймера: ровный кусок из джиттер-буфера — конвейеру.
    func pull() {
        guard let samples = pacer.pull(now: ProcessInfo.processInfo.systemUptime) else {
            return
        }
        deliver(AudioChunk(samples: samples, channelCount: KinectAudioFormat.channelCount,
                           sampleRate: KinectAudioFormat.sampleRate))
    }

    /// «Звук идёт» по первому куску, дальше — конвейеру.
    func deliver(_ chunk: AudioChunk) {
        let (handler, first) = lock.withLock { () -> (AudioCaptureHandler?, Bool) in
            defer { reportedRunning = true }
            return (self.handler, !reportedRunning)
        }
        if first {
            handler?.state(.running)
        }
        handler?.chunk(chunk)
    }

    func logStats(now: TimeInterval) {
        guard now - lastStatsAt >= Self.statsInterval else {
            return
        }
        lastStatsAt = now
        let seconds = now - startedAt
        let stats = pacer.stats
        let rate = seconds > 0 ? Double(stats.received) / seconds : 0
        log.notice("""
        audio: received \(stats.received) in \(String(format: "%.1f", seconds), privacy: .public) s \
        (\(String(format: "%.0f", rate), privacy: .public)/s), delivered \(stats.delivered), inserted \(stats.inserted), \
        dropped \(stats.dropped), reprimes \(stats.reprimes)
        """)
    }
}
