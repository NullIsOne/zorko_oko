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

    /// Замер своих эффектов для отладки; nil — не меряем.
    public private(set) var effectTimes: FramePipeline.EffectTimes?

    /// Мимика аватара для отладки; nil — лица нет или не меряем.
    public private(set) var avatarRig: AvatarRig?

    public var measuresEffects = false {
        didSet {
            pipeline.measuresEffects = measuresEffects
            effectTimes = nil
            avatarRig = nil
        }
    }

    public var outputFormat: OutputFormat {
        didSet {
            settings.outputFormat = outputFormat
            pipeline.outputFormat = outputFormat
        }
    }

    /// «Зеркальное превью»: отражены превью в панели и окне (картинка, скелет, врезка Kinect, рисунок);
    /// кадр собеседнику не меняется. По умолчанию включено: при рисовании в воздухе мазок идёт в ту же
    /// сторону, что рука, как в зеркале.
    public var mirrorsPreview: Bool {
        didSet {
            settings.mirrorsPreview = mirrorsPreview
            pipeline.mirrorsPreview = mirrorsPreview
        }
    }

    /// Читает ли камеру приложение звонка (nil — определить нельзя).
    @ObservationIgnored public var onOutputInUse: ((Bool?) -> Void)?
    /// Средняя яркость цветного кадра 0…1 (для подсказки ночного режима).
    @ObservationIgnored public var onBrightness: ((Double) -> Void)?

    @ObservationIgnored private let pipeline: FramePipeline
    @ObservationIgnored private let settings: SettingsStore
    /// Сколько открыто мест, где видно превью (панель, окно «Эффекты»).
    @ObservationIgnored private var previewViewers = 0

    public init(pipeline: FramePipeline, settings: SettingsStore) {
        self.pipeline = pipeline
        self.settings = settings
        let stored = settings.outputFormat
        self.outputFormat = pipeline.sink.formats.contains(stored) ? stored : pipeline.sink.formats[0]
        self.mirrorsPreview = settings.mirrorsPreview
        pipeline.outputFormat = outputFormat
        pipeline.mirrorsPreview = mirrorsPreview
        pipeline.wantsPreview = false
    }

    /// Панель или окно с превью открылись или закрылись: превью собирается, только пока его кто-то видит.
    public func previewVisibilityChanged(_ isVisible: Bool) {
        previewViewers = max(0, previewViewers + (isVisible ? 1 : -1))
        pipeline.wantsPreview = previewViewers > 0
    }

    /// Строка статуса вывода, когда камера подключена: сколько кадров в секунду реально уходит в неё
    /// (после эффектов), а не сколько даёт источник.
    nonisolated public static func connectedStatusText(_ stats: FramePipeline.Stats) -> String {
        guard stats.outputFps > 0 else {
            return "Камера подключена"
        }
        let base = String(format: "Кадры уходят в камеру, %.0f к/с", stats.outputFps)
        return stats.droppedFps > 0 ? base + " (теряются)" : base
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
        pipeline.onEffectTimes = { [weak self] times in
            Task { @MainActor in
                // Последний замер мог прийти уже после выключения.
                if let self, self.measuresEffects {
                    self.effectTimes = times
                }
            }
        }
        pipeline.onAvatarRig = { [weak self] rig in
            Task { @MainActor in
                if let self, self.measuresEffects, self.avatarRig != rig {
                    self.avatarRig = rig
                }
            }
        }
        pipeline.onSinkConnection = { [weak self] connected in
            Self.log.notice("sink connected: \(connected)")
            Task { @MainActor in
                self?.cameraConnected = connected
            }
        }
        pipeline.onBrightness = { [weak self] brightness in
            Task { @MainActor in
                self?.onBrightness?(brightness)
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
