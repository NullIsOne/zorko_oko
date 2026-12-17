import CoreGraphics
import Observation
import os
import ZorkoCore
import ZorkoProcessing

/// Вывод в виртуальную камеру: формат, подключение, превью и частота кадров для панели.
/// Колбэки конвейера приходят не на главном потоке, сюда они попадают уже на главном.
@MainActor @Observable
public final class OutputController {
    public private(set) var cameraConnected = false
    public private(set) var preview: CGImage?
    public private(set) var stats = FramePipeline.Stats(fps: 0, inputWidth: 0, inputHeight: 0)

    public var outputFormat: OutputFormat {
        didSet {
            settings.outputFormat = outputFormat
            pipeline.outputFormat = outputFormat
        }
    }

    /// Читает ли камеру приложение звонка (nil — определить нельзя).
    @ObservationIgnored public var onOutputInUse: ((Bool?) -> Void)?

    @ObservationIgnored private let pipeline: FramePipeline
    @ObservationIgnored private let settings: SettingsStore

    public init(pipeline: FramePipeline, settings: SettingsStore) {
        self.pipeline = pipeline
        self.settings = settings
        let stored = settings.outputFormat
        self.outputFormat = pipeline.sink.formats.contains(stored) ? stored : pipeline.sink.formats[0]
        pipeline.outputFormat = outputFormat
    }

    public var cameraName: String { pipeline.sink.cameraName }
    public var formats: [OutputFormat] { pipeline.sink.formats }

    public func start() {
        bindCallbacks()
        pipeline.start()
    }

    public func shutdown() {
        pipeline.shutdown()
    }
}

// MARK: - Private

private extension OutputController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "sink")

    func bindCallbacks() {
        pipeline.onPreview = { [weak self] image in
            Task { @MainActor in
                self?.preview = image
            }
        }
        pipeline.onStats = { [weak self] stats in
            Task { @MainActor in
                if let self, self.stats != stats {
                    self.stats = stats
                }
            }
        }
        pipeline.onSinkConnection = { [weak self] connected in
            Self.log.notice("sink connected: \(connected)")
            Task { @MainActor in
                self?.cameraConnected = connected
            }
        }
        pipeline.onOutputInUse = { [weak self] inUse in
            Self.log.notice("output in use: \(inUse.map(String.init) ?? "unknown", privacy: .public)")
            Task { @MainActor in
                self?.onOutputInUse?(inUse)
            }
        }
    }
}
