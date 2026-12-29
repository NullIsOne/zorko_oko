import Foundation
import os
import ZorkoCore
import ZorkoEffectAvatar2D
import ZorkoEffectFilters
import ZorkoEffectImage
import ZorkoEffectLUT
import ZorkoEffectShader
import ZorkoEffects
import ZorkoGestures
import ZorkoInput
import ZorkoInputKinect
import ZorkoKinectDevice
import ZorkoOutput
import ZorkoProcessing
import ZorkoShaderCompiler
import ZorkoVision
import ZvonkoInputKinect
import ZvonkoKit
import ZvonkoProcessing
import ZvonkoSpeech

/// Собирает модули и сервисы и связывает конвейер: источник → обработка → виртуальная камера.
/// Звуковая часть собрана отдельно (`AudioContainer` из ZvonkoKit), здесь её только связывают с картинкой.
/// Зависимости приходят через `init`, поэтому в тестах вместо Kinect, вебки, камеры и микрофонов — фейки.
@MainActor
public final class AppContainer {
    public let settings: SettingsStore
    public let permissions: PermissionsService
    public let sources: SourceManager
    public let kinect: KinectControls
    public let output: OutputController
    public let effects: EffectsController
    /// Библиотека своих эффектов.
    public let effectLibrary: EffectLibrary
    /// Снимок живого кадра: превью нового эффекта и «Кадр-образец».
    public let frameCapturer: FrameCapturer
    /// Заглушки для звонка: «камеры нет» и «Скоро вернусь».
    public let placeholders: PlaceholderController
    /// «Скоро вернусь»: присутствие перед камерой и кнопка «Я отошёл / Я здесь».
    public let presence: PresenceController
    public let audio: AudioContainer
    /// Установка OBS и пошаговое включение OBS Virtual Camera (мост картинки).
    public let obs: ObsInstaller
    /// Жесты в кадре: руки, активная зона, распознавание.
    public let gestures: GestureController
    /// Что делают сработавшие жесты.
    public let gestureActions: GestureActions
    /// Кадр Kinect-датчика для врезки «Скелета» при вебке.
    public let sensorPreview: SensorPreview
    /// Рисование в воздухе.
    public let drawing: DrawingController
    /// Что лежит на ладони.
    public let palmItem: PalmItemController
    /// Субтитры в кадре.
    public let subtitles: SubtitleController
    /// Осанка: напоминания о сутулости.
    public let posture: PostureController

    private let pipeline: FramePipeline

    public init(settings: SettingsStore,
                permissions: PermissionsService,
                sink: any FrameSink,
                kinectDevice: any KinectDevice,
                makeCamera: @escaping (String) -> any VideoSource,
                listCameras: @escaping () -> [CameraInfo],
                audio: AudioContainer,
                analyzer: FrameAnalyzer? = FaceLandmarksAnalyzer(next: HeadTracker(next: PersonMaskAnalyzer())),
                backgroundsDirectory: URL = EffectsController.defaultBackgroundsDirectory,
                placeholdersDirectory: URL = PlaceholderController.defaultDirectory,
                palmItemDirectory: URL = PalmItemController.defaultDirectory,
                effectsDirectory: URL = EffectLibrary.defaultDirectory,
                effectFormats: EffectFormatRegistry = AppContainer.effectFormats(),
                obsFacts: (@Sendable () async -> ObsInstaller.Facts)? = nil,
                speechModels: any SpeechModelProviding = SpeechModels.live(),
                makeTranscriber: @escaping (SubtitleLanguage) -> any SpeechTranscribing = SubtitleController.liveTranscriber,
                postureNotifier: (any PostureNotifying)? = nil) {
        // Присутствие — первым в цепочке (работает, только пока включено «Скоро вернусь»), за ним руки
        // (только пока включены жесты).
        let hands = HandPoseAnalyzer(next: analyzer)
        let detector = PresenceDetector(next: hands)
        // Маска глубины считается на своей очереди: кадр её не ждёт. Рисунок и реакции жестов — поверх эффектов.
        let reactions = ReactionRenderer()
        let canvas = AirCanvas()
        let subtitleRenderer = SubtitleRenderer()
        let pipeline = FramePipeline(sink: sink, analyzer: detector, effects: EffectProcessor(asyncMask: true),
                                     reactions: reactions, canvas: canvas, subtitles: subtitleRenderer)
        self.settings = settings
        self.permissions = permissions
        self.audio = audio
        self.pipeline = pipeline
        let output = OutputController(pipeline: pipeline, settings: settings)
        self.output = output
        self.obs = ObsInstaller(readFacts: obsFacts ?? ObsInstaller.liveFacts(cameraFound: {
            await MainActor.run { output.cameraConnected }
        }))
        self.kinect = KinectControls(device: kinectDevice, settings: settings)
        let sources = SourceManager(settings: settings, kinect: kinectDevice, output: pipeline,
                                    makeCamera: makeCamera, listCameras: listCameras)
        self.sources = sources
        let effects = EffectsController(store: settings, target: pipeline, kinect: kinectDevice,
                                        backgroundsDirectory: backgroundsDirectory)
        self.effects = effects
        let frameCapturer = FrameCapturer(pipeline: pipeline, effects: effects)
        self.frameCapturer = frameCapturer
        effectLibrary = EffectLibrary(settings: settings, registry: effectFormats, directory: effectsDirectory,
                                      capture: frameCapturer) { [weak effects] chain in
            effects?.customEffects = chain
        }
        pipeline.onEffectFailure = { [weak effectLibrary] id, error in
            Task { @MainActor in effectLibrary?.stop(id, because: error) }
        }
        effectLibrary.mirrorsPreview = { [weak output] in output?.mirrorsPreview ?? false }
        let placeholders = PlaceholderController(store: settings, target: pipeline, directory: placeholdersDirectory)
        self.placeholders = placeholders
        let presence = PresenceController(target: pipeline, placeholders: placeholders, detector: detector)
        self.presence = presence
        let gestures = GestureController(store: settings, analyzer: hands) { [audio] in
            audio.sources.state == .running
        }
        self.gestures = gestures
        // Руки от Vision (и глубина Kinect для зоны) — только пока включены жесты. При вебке Kinect работает
        // датчиком жестов в фоне: его кадры только распознаются.
        effects.gesturesNeedHands = gestures.needsHands
        let sensorPreview = SensorPreview()
        self.sensorPreview = sensorPreview
        sources.onSensorFrame = { [hands, sensorPreview] frame in
            hands.analyzeInBackground(frame)
            sensorPreview.offer(frame)
        }
        sources.kinectSensorWanted = gestures.needsHands
        let drawing = DrawingController(canvas: canvas)
        drawing.apply(gestures.settings.drawing)
        self.drawing = drawing
        gestures.onNeedsHandsChange = { [weak effects, weak sources, weak drawing] needsHands in
            effects?.gesturesNeedHands = needsHands
            sources?.kinectSensorWanted = needsHands
            // Без рук перо не видно: рисование выключается вместе с жестами.
            if !needsHands {
                drawing?.setOn(false)
            }
        }
        reactions.style = gestures.settings.reactionStyle
        gestures.onReactionStyleChange = { [reactions] style in
            reactions.style = style
        }
        subtitles = SubtitleController(store: settings, renderer: subtitleRenderer, pipeline: audio.controller.processor.pipeline,
                                       permission: permissions.speech, models: speechModels,
                                       makeTranscriber: makeTranscriber)
        posture = PostureController(store: settings, analyzer: analyzer as? FaceLandmarksAnalyzer,
                                    permission: permissions.notifications, notifier: postureNotifier ?? PostureNotifier())
        // Мьют микрофона: субтитры молчат и стираются.
        audio.controller.onMuteChange = { [weak subtitles] muted in
            subtitles?.microphoneMuted = muted
        }
        let palmItem = PalmItemController(gestures: gestures, directory: palmItemDirectory)
        self.palmItem = palmItem
        let gestureActions = GestureActions(reactions: reactions, bindings: { [weak gestures] in
            gestures?.settings.bindings ?? GestureBindings()
        }, sources: sources, effects: effects, presence: presence, drawing: drawing, microphone: audio.controller,
           stickers: { [weak palmItem] gesture in
            gesture == .palmItem ? palmItem?.sticker : GestureActions.defaultSticker(for: gesture)
        })
        self.gestureActions = gestureActions
        gestures.isDrawing = { [weak drawing] in drawing?.isDrawing == true }
        gestures.onStep = { [weak drawing, weak gestureActions] step in
            drawing?.process(step)
            gestureActions?.update(step)
        }
        gestures.onEvent = { [weak gestureActions] event in
            gestureActions?.perform(event)
        }
        // Глубина Kinect для порога расстояния детектора — только пока включена автоматика.
        effects.presenceNeedsDepth = placeholders.settings.autoAway
        placeholders.onChange = { [weak presence, weak effects, weak placeholders] in
            presence?.settingsChanged()
            effects?.presenceNeedsDepth = placeholders?.settings.autoAway ?? false
        }
        // Цепочка: глаза и рот → положение головы → маска людей.
        if let tracker = (analyzer as? HeadTracker) ?? ((analyzer as? FaceLandmarksAnalyzer)?.next as? HeadTracker) {
            Self.connectHeadTracker(tracker, to: audio)
        }
        bind()
    }

    /// Форматы своих эффектов. Новый формат — новый модуль и строка здесь. `shaders` — кто компилирует шейдеры:
    /// в приложении отдельный процесс, в тестах — сам процесс тестов.
    public nonisolated static func effectFormats(shaders: any ShaderCompiling = XPCShaderCompiler()) -> EffectFormatRegistry {
        EffectFormatRegistry([LUTFormat(), OverlayFormat(), StencilFormat(), TextureFormat(), FilterChainFormat(),
                              ShaderFormat(compiler: shaders), SpriteAvatarFormat()])
    }

    /// Настоящие устройства. `usesOwnExtension` — выводить в своё расширение «Zorko Camera», а не в OBS.
    public static func live(usesOwnExtension: Bool) -> AppContainer {
        let settings = SettingsStore(defaults: settingsDefaults())
        let sink: any FrameSink = usesOwnExtension ? ZorkoCameraSink() : ObsVirtualCameraSink()
        let permissions = PermissionsService()
        // Одно устройство Kinect на картинку и микрофоны.
        let kinectConnection = KinectConnection()
        return AppContainer(settings: settings,
                            permissions: permissions,
                            sink: sink,
                            kinectDevice: KinectSource(mode: settings.kinectMode, connection: kinectConnection),
                            makeCamera: { SystemCameraSource(cameraID: $0) },
                            listCameras: CameraList.available,
                            audio: .live(settings: settings.audio, permission: permissions.microphone,
                                         makeKinectSource: { KinectAudioSource(connection: kinectConnection) }))
    }

    /// Аргумент запуска для замеров и проверок: свой набор настроек вместо настроек пользователя.
    public static let settingsSuiteArgument = "ZorkoSettingsSuite"

    /// `-ZorkoSettingsSuite <имя>` при запуске — настройки читаются и пишутся в отдельный `UserDefaults(suiteName:)`,
    /// настройки пользователя не трогаются. Без аргумента — обычные настройки приложения.
    public static func settingsDefaults(arguments: UserDefaults = .standard) -> UserDefaults {
        guard let suite = arguments.string(forKey: settingsSuiteArgument), !suite.isEmpty,
              let defaults = UserDefaults(suiteName: suite)
        else {
            return .standard
        }
        log.notice("settings suite \(suite, privacy: .public)")
        return defaults
    }

    public func start() {
        // Для отчёта 0.1: нужен ли Kinect разрешение «Камера» (ожидаем, что нет — он идёт через libusb).
        Self.log.notice("camera permission at start: \(self.permissions.cameraStatus.rawValue)")
        output.start()
        sources.start()
        audio.start()
        effects.startNightMonitor()
        effectLibrary.start()
        subtitles.start()
        posture.start()
    }

    public func shutdown() {
        posture.shutdown()
        subtitles.shutdown()
        effects.stopNightMonitor()
        audio.shutdown()
        sources.shutdown()
        output.shutdown()
    }
}

// MARK: - Private

private extension AppContainer {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "source")

    /// Луч микрофона «за мной»: голова в кадре → угол луча. Vision ищет лицо, только пока выбран этот режим.
    static func connectHeadTracker(_ tracker: HeadTracker, to audio: AudioContainer) {
        let audioPipeline = audio.controller.processor.pipeline
        tracker.shouldTrack = { audioPipeline.settings.beamMode == .followMe }
        audio.controller.headDirection = tracker
    }

    func bind() {
        output.onOutputInUse = { [weak self] inUse in
            self?.kinect.outputInUseChanged(inUse)
            self?.posture.cameraInUse = inUse
        }
        sources.onStateChange = { [weak self] state, selection in
            self?.kinect.kinectRunningChanged(selection == .kinect && state == .running)
            self?.posture.sourceChanged(to: PostureSource(selection))
            self?.updateEffectsSource()
        }
        kinect.onModeChange = { [weak self] mode in
            self?.kinectModeChanged(mode)
        }
        effects.onNightModeChange = { [weak self] night in
            self?.kinect.mode = night ? .infrared : .color
        }
        // Приватность в такт речи: громкость звука уходит в конвейер кадров.
        let framePipeline = pipeline
        audio.controller.onLevel = { level in
            framePipeline.setAudioLevel(level)
        }
        // Хлопок ладонями подтверждается пиком звука.
        audio.controller.onOnset = { [weak self] time in
            self?.gestures.noteSoundOnset(time)
        }
        output.onBrightness = { [weak self] brightness in
            self?.effects.brightnessChanged(brightness)
        }
        bindPosture()
        if effects.settings.nightMode, kinect.mode != .infrared {
            kinect.mode = .infrared
        }
        updateEffectsSource()
    }

    /// Осанка: звонок виден и по микрофону (мост OBS не говорит, читают ли камеру), на Kinect нужна глубина,
    /// наклон мотора сбрасывает эталон.
    func bindPosture() {
        posture.sourceChanged(to: PostureSource(sources.selection))
        audio.output.onListenedChange = { [weak self] listened in
            self?.posture.microphoneListened = listened
        }
        kinect.onTiltChange = { [weak self] in
            self?.posture.kinectTiltChanged()
        }
        effects.postureNeedsDepth = posture.settings.enabled
        posture.onEnabledChange = { [weak self] enabled in
            self?.effects.postureNeedsDepth = enabled
        }
    }

    /// «Цвет» в панели выключает ночной режим; «ИК» без него — сырая ИК-картинка, как в 0.1.
    func kinectModeChanged(_ mode: VideoMode) {
        if mode == .color, effects.settings.nightMode {
            effects.settings.nightMode = false
        }
        updateEffectsSource()
    }

    /// Глубина есть только у Kinect; в ИК края маски только по глубине.
    func updateEffectsSource() {
        let isKinect = sources.selection == .kinect
        // В звонок идёт вебка, а руки видит Kinect — реакции снизу по центру, а не у руки.
        gestureActions.usesFixedPosition = !isKinect
        effects.sourceChanged(hasDepth: isKinect, isInfrared: isKinect && kinect.mode == .infrared)
    }
}
