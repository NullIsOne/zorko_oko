@preconcurrency import CoreMediaIO
import Foundation
import IOKit.audio
import ZorkoShared

/// Устройство «Zorko Camera»: source-поток для приложений звонков и sink-поток, куда пишет хост.
/// Каждые 1/30 с забираем свежий кадр из sink и отдаём в source; если хоста нет — заглушку.
final class DeviceSource: NSObject, CMIOExtensionDeviceSource, @unchecked Sendable {
    static let frameDuration = CMTime(value: 1, timescale: CMTimeScale(OutputFormat.frameRate))
    /// Кадр хоста старше этого считается устаревшим: показываем заглушку.
    static let staleAfterNanoseconds: UInt64 = 1_500_000_000
    static let outputFormats: [OutputFormat] = [.hd720, .vga]

    private static let streamFormats = outputFormats.compactMap(streamFormat)

    private let localizedName: String
    private(set) lazy var device = CMIOExtensionDevice(localizedName: localizedName, deviceID: ZorkoIdentity.deviceUUID,
                                                       legacyDeviceID: ZorkoIdentity.deviceUID, source: self)
    private lazy var sourceStream = SourceStream(localizedName: "\(localizedName).Video",
                                                 streamID: ZorkoIdentity.sourceStreamUUID,
                                                 formats: Self.streamFormats, device: self)
    private lazy var sinkStream = SinkStream(localizedName: "\(localizedName).Sink",
                                             streamID: ZorkoIdentity.sinkStreamUUID,
                                             formats: Self.streamFormats, device: self)

    private let queue = DispatchQueue(label: "io.github.nullisone.zorkooko.camera.device", qos: .userInteractive)
    private let placeholder = Placeholder()
    private let renderer = FrameRenderer()
    private var timer: DispatchSourceTimer?

    // Только на `queue`.
    private var sourceRunning = false
    private var sourceFormat: OutputFormat = .hd720
    private var sinkClient: CMIOExtensionClient?
    private var consuming = false
    private var latestFrame: CVPixelBuffer?
    private var latestFrameAt: UInt64 = 0

    init(localizedName: String) {
        self.localizedName = localizedName
        super.init()
        // Ленивые свойства создаются здесь, на потоке инициализации, до работы очереди `queue`.
        do {
            // Порядок важен: хост ищет sink по направлению, но source идёт первым.
            try device.addStream(sourceStream.stream)
            try device.addStream(sinkStream.stream)
        } catch {
            fatalError("Не удалось добавить потоки: \(error.localizedDescription)")
        }
    }

    // MARK: - CMIOExtensionDeviceSource

    var availableProperties: Set<CMIOExtensionProperty> {
        [.deviceTransportType, .deviceModel]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionDeviceProperties
    {
        let deviceProperties = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            deviceProperties.transportType = Int(kIOAudioDeviceTransportTypeVirtual)
        }
        if properties.contains(.deviceModel) {
            deviceProperties.model = ZorkoIdentity.cameraModel
        }
        return deviceProperties
    }

    func setDeviceProperties(_: CMIOExtensionDeviceProperties) throws {}

    // MARK: - Потоки

    func sourceFormatChanged(_ index: Int) {
        queue.async { self.sourceFormat = Self.outputFormats[index] }
    }

    func startSource() {
        queue.async {
            self.sourceRunning = true
            self.updateTimer()
        }
    }

    func stopSource() {
        queue.async {
            self.sourceRunning = false
            self.updateTimer()
        }
    }

    func startSink(client: CMIOExtensionClient) {
        queue.async {
            self.sinkClient = client
            self.consuming = false
            self.updateTimer()
        }
    }

    func stopSink() {
        queue.async {
            self.sinkClient = nil
            self.latestFrame = nil
            self.updateTimer()
        }
    }
}

// MARK: - Private

private extension DeviceSource {
    static func streamFormat(_ format: OutputFormat) -> CMIOExtensionStreamFormat? {
        var description: CMFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_32BGRA,
                                             width: Int32(format.width), height: Int32(format.height),
                                             extensions: nil, formatDescriptionOut: &description) == noErr,
              let description
        else {
            return nil
        }
        return CMIOExtensionStreamFormat(formatDescription: description, maxFrameDuration: frameDuration,
                                         minFrameDuration: frameDuration, validFrameDurations: nil)
    }

    /// Таймер работает, пока есть хоть один поток: иначе расширение ничего не делает.
    func updateTimer() {
        let needed = sourceRunning || sinkClient != nil
        if needed, timer == nil {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.schedule(deadline: .now(), repeating: CMTimeGetSeconds(Self.frameDuration), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        } else if !needed, let timer {
            timer.cancel()
            self.timer = nil
        }
    }

    func tick() {
        consumeFromSink()
        guard sourceRunning else {
            return
        }
        let now = SampleBuffers.hostTimeNow
        let nowNs = SampleBuffers.nanoseconds(now)
        let frame: CVPixelBuffer? = if let latestFrame, nowNs &- latestFrameAt < Self.staleAfterNanoseconds {
            fitted(latestFrame)
        } else {
            placeholder.buffer(for: sourceFormat)
        }
        guard let frame, let sampleBuffer = SampleBuffers.make(frame, time: now) else {
            return
        }
        sourceStream.stream.send(sampleBuffer, discontinuity: [], hostTimeInNanoseconds: nowNs)
    }

    /// Хост пишет кадры в выбранном в панели разрешении; если приложение звонка выбрало другое — подгоняем.
    func fitted(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        if CVPixelBufferGetWidth(buffer) == sourceFormat.width, CVPixelBufferGetHeight(buffer) == sourceFormat.height {
            return buffer
        }
        return renderer.render(buffer, to: sourceFormat)
    }

    func consumeFromSink() {
        guard let client = sinkClient, !consuming else {
            return
        }
        consuming = true
        sinkStream.stream.consumeSampleBuffer(from: client) { [weak self] sampleBuffer, sequence, _, hasMore, _ in
            guard let self else {
                return
            }
            queue.async {
                self.consuming = false
                guard let sampleBuffer, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                    return
                }
                let nowNs = SampleBuffers.nanoseconds(SampleBuffers.hostTimeNow)
                self.latestFrame = pixelBuffer
                self.latestFrameAt = nowNs
                let output = CMIOExtensionScheduledOutput(sequenceNumber: sequence, hostTimeInNanoseconds: nowNs)
                self.sinkStream.stream.notifyScheduledOutputChanged(output)
                // В очереди есть ещё кадры: забираем сразу, чтобы не копить задержку.
                if hasMore { self.consumeFromSink() }
            }
        }
    }
}
