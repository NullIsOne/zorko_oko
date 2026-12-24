import Accelerate
import Foundation
import os
import ZorkoCore

/// Громкость до и после обработки: «до» — для эффектов картинки и индикатора источника, «после» — что слышит звонок.
public struct AudioLevels: Sendable, Equatable {
    public var input: AudioLevel
    public var output: AudioLevel
    /// Откуда звук (только у массива микрофонов, Kinect).
    public var direction: SoundDirection?
    /// Куда сейчас смотрит луч, °; nil — луча нет.
    public var beam: Double?
    /// Громкость для эффектов картинки (приватность в такт речи): выход после чистки и направленного шлюза,
    /// до смены голоса; «говорит» и пики — только на речи по VAD RNNoise и при открытом шлюзе, чтобы телевизор
    /// или музыка за стеной не анимировали картинку.
    public var speech: AudioLevel
    /// Когда был последний резкий пик (хлопок, стук) по сырому звуку, часы хоста; держится до следующего,
    /// чтобы прореживание громкости его не потеряло.
    public var onset: TimeInterval?

    public init(input: AudioLevel, output: AudioLevel, direction: SoundDirection? = nil, beam: Double? = nil,
                speech: AudioLevel? = nil, onset: TimeInterval? = nil) {
        self.input = input
        self.output = output
        self.direction = direction
        self.beam = beam
        self.speech = speech ?? output
        self.onset = onset
    }

    public static let silence = AudioLevels(input: .silence, output: .silence)
}

/// Звуковой конвейер: кусок от источника → громкость → моно (у Kinect — луч по 4 микрофонам и направление
/// GCC-PHAT) → 48 кГц → эхоподавление (если есть опора)
/// → шумоподавление RNNoise → автоусиление с ограничителем → шумовой порог → громкость после обработки → вывод
/// → смена голоса → вывод (`AudioSink`). Громкость «после обработки» (её берут эффекты картинки) считается
/// до смены голоса.
///
/// Вызывается на рабочем потоке источника (не на потоке реального времени). Замок держится только на время
/// обработки куска, на главный поток ничего не ждёт. Каждая обработка работает, только когда включена.
public final class AudioPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = AudioLevelMeter()
    private var onsets = SoundOnsetDetector()
    private var lastOnset: TimeInterval?
    private var outputMeter = AudioLevelMeter()
    private var resampler: AudioResampler?
    private var suppressor: NoiseSuppressor?
    private var echo: EchoCanceller?
    private var referenceResampler: AudioResampler?
    private var lastReferenceAt: TimeInterval = -.infinity
    private let autoGain = AutoGain()
    private let gate = NoiseGate()
    private let normalizer = LevelNormalizer()
    private let highPass = HighPassFilter()
    private let humNotch = HumNotch()
    /// VAD, когда шумоподавление выключено: тот же RNNoise, но его выход не используется.
    private var vadOnly: NoiseSuppressor?
    /// Сколько ещё считать речь после последнего кадра с VAD ≥ 0,5 (паузы внутри слов), с.
    private var speechHold: TimeInterval = 0
    /// Удержание «речи» между кадрами VAD.
    public static let speechHoldTime: TimeInterval = 0.15
    /// Порог VAD для картинки строже, чем для подмеса: на музыке RNNoise иногда даёт 0,5–0,8, на речи — 0,9+
    /// (замер: музыка ≥0,8 — 0 % кадров, речь — 86 %).
    public static let speechProbability: Float = 0.8
    /// Источник — массив микрофонов Kinect: профиль «дальний микрофон».
    private var lockedFarField = false
    private let voice = VoiceChanger()
    private var lockedSink: (any AudioSink)?
    private var lockedRecorder: SoundCheckRecorder?
    private var lockedShowsDirection = false
    private var lockedSettings: AudioProcessingSettings
    private var lockedOutputLevel = AudioLevel.silence
    private var estimator: DirectionEstimator?
    private var beamformer: Beamformer?
    private var postFilter: SpatialPostFilter?
    private var directionGate: DirectionalGate?
    /// Направленный шлюз работает на луче уже этой ширины.
    public static let gateMaxWidth = 0.5
    /// Предпросмотр шлюза, с. Решения принимаются по входу, а выход отстаёт на обработку: с шумоподавлением
    /// (RNNoise, ~20 мс) этого хватает — на записи владельца 16 и 32 мс начала слов не улучшили. Без него
    /// задержка всего ~17 мс, и шлюз срезал бы первые 10–20 мс слова — тогда выход задерживается на 16 мс.
    public static func gateLookahead(noiseSuppression: Bool) -> TimeInterval {
        noiseSuppression ? 0 : 0.016
    }
    /// Ширина луча, с которой постфильтр выключается (широкий луч — без него).
    public static let postFilterMaxWidth = 0.95
    private var lastDirection: SoundDirection?
    private var directionTracker = DirectionTracker()
    /// Свежая сырая оценка направления этого куска (для шлюза).
    private var lastEstimate: SoundDirection?
    private var lockedHeadDirection: (any HeadDirectionProvider)?
    private var lockedBypass: Set<AudioStage> = []
    private var lockedStageTap: (@Sendable (AudioStage, [Float], Double) -> Void)?
    private var lockedSpeechTap: SpeechAudioTap?
    private var lockedMuted = false

    /// Луч на звук поворачивается только по уверенной оценке во время речи.
    public static let directionConfidence = 0.25
    /// Как быстро луч догоняет цель, с.
    public static let steeringTime: TimeInterval = 0.3

    public init(settings: AudioProcessingSettings = AudioProcessingSettings()) {
        lockedSettings = settings
    }

    /// Куда уходит звук; nil — только громкость (вывод не выбран или ещё не готов).
    public var sink: (any AudioSink)? {
        get { lock.withLock { lockedSink } }
        set { lock.withLock { lockedSink = newValue } }
    }

    /// Направление звука кому-то показывают (открыто окно «Звук»). Без этого GCC-PHAT считается, только когда
    /// луч идёт «на звук», — иначе он зря ест процессор.
    public var showsDirection: Bool {
        get { lock.withLock { lockedShowsDirection } }
        set { lock.withLock { lockedShowsDirection = newValue } }
    }

    /// «Проверить звук»: получает ровно то, что уходит в звонок.
    public var recorder: SoundCheckRecorder? {
        get { lock.withLock { lockedRecorder } }
        set { lock.withLock { lockedRecorder = newValue } }
    }

    public var settings: AudioProcessingSettings {
        get { lock.withLock { lockedSettings } }
        set {
            lock.withLock {
                if !newValue.noiseSuppression {
                    suppressor = nil
                }
                if !newValue.echoCancellation {
                    echo = nil
                }
                if newValue.autoGain != lockedSettings.autoGain {
                    autoGain.reset()
                }
                lockedSettings = newValue
            }
        }
    }

    /// Опора без звука дольше этого — эхоподавление не работает (нечего вычитать).
    public static let referenceTimeout: TimeInterval = 1

    /// Опора для эхоподавления: что играет из динамиков (запись системного звука). Любая частота и каналы.
    /// Зовётся с потока опоры.
    public func pushReference(_ chunk: AudioChunk) {
        lock.withLock {
            guard lockedSettings.echoCancellation else {
                return
            }
            if referenceResampler?.inputRate != chunk.sampleRate {
                referenceResampler = AudioResampler(inputRate: chunk.sampleRate)
            }
            let mono = AudioMix.mono(chunk)
            let samples = referenceResampler?.process(mono) ?? mono
            let canceller = echo ?? EchoCanceller()
            echo = canceller
            canceller.pushReference(samples)
            lastReferenceAt = ProcessInfo.processInfo.systemUptime
        }
    }

    /// Эхоподавление сейчас работает: включено и опора идёт.
    public var isEchoCancelling: Bool {
        lock.withLock { lockedSettings.echoCancellation && hasFreshReference }
    }

    /// Положение головы для луча «за мной» (задаёт приложение с картинкой).
    public var headDirection: (any HeadDirectionProvider)? {
        get { lock.withLock { lockedHeadDirection } }
        set { lock.withLock { lockedHeadDirection = newValue } }
    }

    /// Обойти звенья (Debug, A/B на «Проверить звук»): звено не трогает звук. Шумоподавление при обходе
    /// продолжает считать VAD для остальных звеньев, его выход не используется.
    public var bypass: Set<AudioStage> {
        get { lock.withLock { lockedBypass } }
        set { lock.withLock { lockedBypass = newValue.filter(\.isBypassable) } }
    }

    /// Отвод после каждого звена: звено, звук после него, частота (разбор по звеньям). Зовётся под замком
    /// конвейера на его потоке — только копировать.
    var stageTap: (@Sendable (AudioStage, [Float], Double) -> Void)? {
        get { lock.withLock { lockedStageTap } }
        set { lock.withLock { lockedStageTap = newValue } }
    }

    /// Отвод для распознавания речи (субтитры): звук после чистки и шлюза, до смены голоса. nil — не отводится.
    public var speechTap: SpeechAudioTap? {
        get { lock.withLock { lockedSpeechTap } }
        set { lock.withLock { lockedSpeechTap = newValue } }
    }

    /// Мьют: в звонок и «Проверить звук» идёт тишина той же длины, в распознавание речи звук не отводится,
    /// громкость после обработки — тишина. Обработка продолжает слушать звук (шумовой пол, эхо, автоусиление),
    /// поэтому после анмьюта звук сразу чистый. Не сохраняется.
    public var isMuted: Bool {
        get { lock.withLock { lockedMuted } }
        set { lock.withLock { lockedMuted = newValue } }
    }

    /// Громкость после обработки (последний кусок).
    public var outputLevel: AudioLevel { lock.withLock { lockedOutputLevel } }

    /// Сейчас работает профиль «дальний микрофон» (Kinect в паре метров от говорящего): уровень подготавливается
    /// перед шумоподавлением, автоусиление медленнее и не раздувает шум, порог выключен.
    public var isFarField: Bool { lock.withLock { lockedFarField } }

    /// Обработать кусок и вернуть громкость до обработки (её же берут эффекты картинки).
    @discardableResult
    public func process(_ chunk: AudioChunk) -> AudioLevel {
        processLevels(chunk).input
    }

    /// Обработать кусок и вернуть громкость до и после обработки.
    @discardableResult
    public func processLevels(_ chunk: AudioChunk) -> AudioLevels {
        lock.withLock {
            let input = meter.process(chunk)
            if let onset = onsets.process(chunk) {
                lastOnset = onset
            }
            let farField = chunk.channelCount == MicArrayGeometry.kinect.positions.count
            if farField != lockedFarField {
                lockedFarField = farField
                normalizer.reset()
                highPass.reset()
                humNotch.reset()
                autoGain.reset()
            }
            let (mixed, beam) = combine(chunk, speaking: input.isSpeaking)
            var samples = resample(mixed, rate: chunk.sampleRate)
            tap(.resample, samples)
            samples = clean(samples)
            if let directionGate {
                let gated = directionGate.process(samples)
                if !lockedBypass.contains(.directionalGate) {
                    samples = gated
                }
                tap(.directionalGate, samples)
            }
            if lockedMuted {
                samples = [Float](repeating: 0, count: samples.count)
            }
            let output = outputMeter.process(AudioChunk(samples: samples, channelCount: 1,
                                                        sampleRate: AudioSinkFormat.sampleRate, time: chunk.time))
            lockedOutputLevel = output
            let speech = speechLevel(output, samples: samples, duration: chunk.duration)
            if !lockedMuted {
                lockedSpeechTap?.push(samples)
            }
            voice.isEnabled = lockedSettings.voiceEnabled
            voice.parameters = lockedSettings.voice
            samples = voice.process(samples)
            if let recorder = lockedRecorder, recorder.isDebugging {
                recorder.appendDebug(raw: chunk, trace: trace(input: input, output: output, recorder: recorder))
            }
            samples.withUnsafeBufferPointer { buffer in
                lockedSink?.write(buffer)
                lockedRecorder?.append(buffer)
            }
            return AudioLevels(input: input, output: output, direction: lastDirection, beam: beam, speech: speech,
                               onset: lastOnset)
        }
    }

    /// Источник сменился: громкость, шумовой пол, ресемплер и обработки — заново.
    public func reset() {
        lock.withLock {
            meter.reset()
            onsets.reset()
            outputMeter.reset()
            resampler = nil
            suppressor = nil
            echo?.reset()
            estimator = nil
            beamformer = nil
            postFilter = nil
            directionGate = nil
            directionTracker.reset()
            lastDirection = nil
            lastEstimate = nil
            autoGain.reset()
            gate.reset()
            normalizer.reset()
            highPass.reset()
            humNotch.reset()
            vadOnly = nil
            speechHold = 0
            voice.reset()
            lockedOutputLevel = .silence
            lockedSpeechTap?.restart()
        }
    }
}

// MARK: - Private

private extension AudioPipeline {
    /// Под `lock`: каналы → моно. Массив Kinect (4 канала) — направление звука и луч; остальное — среднее.
    func combine(_ chunk: AudioChunk, speaking: Bool) -> ([Float], Double?) {
        let geometry = MicArrayGeometry.kinect
        guard chunk.channelCount == geometry.positions.count else {
            return (AudioMix.mono(chunk), nil)
        }
        let mode = lockedSettings.beamMode
        let gateActive = mode != .off && lockedSettings.beamWidth < Self.gateMaxWidth
        if lockedShowsDirection || mode == .followSound || gateActive {
            if estimator?.sampleRate != chunk.sampleRate {
                estimator = DirectionEstimator(geometry: geometry, sampleRate: chunk.sampleRate)
            }
            let estimate = estimator?.process(chunk)
            lastEstimate = estimate
            // Направление для окна и луча «на звук» — только когда его показывают или ведут по нему луч;
            // шлюзу узкого луча хватает сырой оценки.
            if lockedShowsDirection || mode == .followSound {
                lastDirection = directionTracker.update(estimate, speaking: speaking, duration: chunk.duration)
            } else {
                directionTracker.reset()
                lastDirection = nil
            }
        } else {
            estimator = nil
            directionTracker.reset()
            lastDirection = nil
            lastEstimate = nil
        }
        guard mode != .off else {
            beamformer = nil
            postFilter = nil
            directionGate = nil
            return (AudioMix.mono(chunk), nil)
        }
        let beamformer = (self.beamformer?.sampleRate == chunk.sampleRate ? self.beamformer : nil)
            ?? Beamformer(geometry: geometry, sampleRate: chunk.sampleRate)
        self.beamformer = beamformer
        beamformer.width = Float(min(max(lockedSettings.beamWidth, 0), 1))
        if let target = beamTarget(mode: mode, current: beamformer.steering, speaking: speaking) {
            let k = 1 - exp(-chunk.duration / Self.steeringTime)
            beamformer.steer(to: beamformer.steering + (target - beamformer.steering) * k)
        }
        let beamed = beamformer.process(chunk)
        lockedStageTap?(.beam, beamed, chunk.sampleRate)
        let width = min(max(lockedSettings.beamWidth, 0), 1)
        guard width < Self.postFilterMaxWidth, !lockedBypass.contains(.postFilter) else {
            postFilter = nil
            updateGate(width: width, steering: beamformer.steering, speaking: speaking)
            return (beamed, beamformer.steering)
        }
        // Постфильтр по согласованности фаз: delay-and-sum на 22,6 см сбоку глушит слабо (около 1 dB на речи
        // с 60°), с ним — 18 dB на узком луче. Уже луч — меньше допустимый разброс задержек.
        let post = (postFilter?.sampleRate == chunk.sampleRate ? postFilter : nil)
            ?? SpatialPostFilter(geometry: geometry, sampleRate: chunk.sampleRate)
        postFilter = post
        post.steering = beamformer.steering
        post.spread = Float(1.5 + 2.5 * width)
        post.beamDelay = Int((beamformer.latency * chunk.sampleRate).rounded())
        updateGate(width: width, steering: beamformer.steering, speaking: speaking)
        let filtered = post.process(chunk, beam: beamed)
        lockedStageTap?(.postFilter, filtered, chunk.sampleRate)
        return (filtered, beamformer.steering)
    }

    /// Под `lock`: строка следа обработки для записи разбора.
    func trace(input: AudioLevel, output: AudioLevel, recorder: SoundCheckRecorder) -> SoundCheckRecorder.TraceEntry {
        SoundCheckRecorder.TraceEntry(
            time: recorder.duration, inputDB: input.envelopeDB, inputPeakDB: input.peakDB, outputDB: output.envelopeDB,
            farField: lockedFarField, normalizerGainDB: lockedFarField && lockedSettings.noiseSuppression ? normalizer.gainDB : 0,
            agcGainDB: lockedSettings.autoGain ? autoGain.gainDB : 0, agcNoiseFloorDB: autoGain.noiseFloorDB,
            voiceProbability: lockedSettings.noiseSuppression ? suppressor?.voiceProbability : nil
        )
    }

    /// Под `lock`: громкость для картинки — выход, но «говорит» и пики только на речи по VAD RNNoise (≥ 0,8, с удержанием
    /// `speechHoldTime`) и при открытом направленном шлюзе. Без шумоподавления VAD даёт отдельный RNNoise.
    func speechLevel(_ output: AudioLevel, samples: [Float], duration: TimeInterval) -> AudioLevel {
        let probability: Float
        if lockedSettings.noiseSuppression, let suppressor {
            vadOnly = nil
            probability = suppressor.voiceProbability
        } else {
            let vad = vadOnly ?? NoiseSuppressor()
            vadOnly = vad
            _ = vad.process(samples)
            probability = vad.voiceProbability
        }
        speechHold = probability >= Self.speechProbability ? Self.speechHoldTime : max(0, speechHold - duration)
        let voiced = speechHold > 0 && (directionGate?.isOpen ?? true)
        guard !voiced else {
            return output
        }
        var level = output
        level.isSpeaking = false
        level.peakDB = level.envelopeDB
        return level
    }

    /// Под `lock`: шлюз узкого луча — создать, обновить по свежей оценке направления или убрать на широком луче.
    func updateGate(width: Double, steering: Double, speaking: Bool) {
        guard width < Self.gateMaxWidth else {
            directionGate = nil
            return
        }
        let lookahead = Self.gateLookahead(noiseSuppression: lockedSettings.noiseSuppression)
        let gate = directionGate.flatMap { $0.lookahead == lookahead ? $0 : nil } ?? DirectionalGate(lookahead: lookahead)
        directionGate = gate
        gate.tolerance = 15 + 25 * width
        gate.update(lastEstimate, target: steering, speaking: speaking)
    }

    /// Под `lock`: куда вести луч; nil — оставить, где есть.
    func beamTarget(mode: BeamMode, current _: Double, speaking: Bool) -> Double? {
        switch mode {
        case .off, .straight:
            return 0
        case .followSound:
            guard speaking, let direction = lastDirection, direction.confidence >= Self.directionConfidence else {
                return nil
            }
            return direction.degrees
        case .followMe:
            return lockedHeadDirection?.headDegrees
        }
    }

    /// Под `lock`.
    var hasFreshReference: Bool {
        ProcessInfo.processInfo.systemUptime - lastReferenceAt < Self.referenceTimeout
    }

    /// Под `lock`.
    func resample(_ mono: [Float], rate: Double) -> [Float] {
        if resampler?.inputRate != rate {
            resampler = AudioResampler(inputRate: rate)
        }
        return resampler?.process(mono) ?? mono
    }

    /// Под `lock`: шумоподавление → автоусиление → порог, по настройкам. Дальний микрофон (Kinect): перед
    /// шумоподавлением уровень подтягивается к обычной речи — иначе RNNoise режет тихую речь до обрывков;
    /// автоусиление медленное, порог не работает (он рвёт тихую речь на паузах).
    func clean(_ input: [Float]) -> [Float] {
        let settings = lockedSettings
        let farField = lockedFarField
        var samples = input
        if settings.echoCancellation, hasFreshReference, let echo {
            samples = stage(.echo, samples) { echo.process($0) }
        }
        if farField {
            // Постоянная составляющая, гул 50 Гц и низкий шум Kinect — до любого усиления; гармоники сети
            // (частота определяется сама по паузам) — режекцией.
            samples = stage(.highPass, samples) { highPass.process($0) }
            let isPause = settings.noiseSuppression && (suppressor?.voiceProbability ?? 1) < 0.2
            samples = stage(.humNotch, samples) { humNotch.process($0, isPause: isPause) }
        }
        if farField, settings.noiseSuppression {
            let voiceActive = (suppressor?.voiceProbability ?? 1) >= 0.5
            samples = stage(.normalizer, samples) { normalizer.process($0, voiceActive: voiceActive) }
        }
        var voiceProbability: Float?
        if settings.noiseSuppression {
            let suppressor = self.suppressor ?? NoiseSuppressor()
            self.suppressor = suppressor
            suppressor.strength = Float(settings.suppressionStrength)
            samples = stage(.noiseSuppression, samples) { suppressor.process($0) }
            voiceProbability = suppressor.voiceProbability
        }
        if settings.autoGain {
            autoGain.profile = farField ? .far : .near
            autoGain.targetDB = Float(settings.targetLevelDB)
            // С шумоподавлением усиление растёт только на речи по его VAD: в паузах остаток шумоподавления
            // (гудение, «музыкальный шум») не раздувается.
            samples = stage(.autoGain, samples) { autoGain.process($0, voiceProbability: voiceProbability) }
        }
        if settings.noiseGate, !farField {
            gate.thresholdDB = Float(settings.gateThresholdDB)
            samples = stage(.noiseGate, samples) { gate.process($0) }
        }
        return samples
    }

    /// Под `lock`: звено обработки с обходом и отводом. Обойдённое звено всё равно работает (его состояние —
    /// VAD, оценки шума — нужно остальным), но звук идёт мимо.
    func stage(_ stage: AudioStage, _ samples: [Float], _ body: ([Float]) -> [Float]) -> [Float] {
        let processed = body(samples)
        let result = lockedBypass.contains(stage) ? samples : processed
        tap(stage, result)
        return result
    }

    /// Под `lock`: отвод звука 48 кГц после звена.
    func tap(_ stage: AudioStage, _ samples: [Float]) {
        lockedStageTap?(stage, samples, AudioSinkFormat.sampleRate)
    }
}

/// Сведение каналов.
public enum AudioMix {
    /// Среднее всех каналов: моно той же длины в сэмплах на канал.
    public static func mono(_ chunk: AudioChunk) -> [Float] {
        let channels = chunk.channelCount
        let frames = chunk.frameCount
        guard channels > 1 else {
            return Array(chunk.samples.prefix(frames))
        }
        return [Float](unsafeUninitializedCapacity: frames) { output, count in
            guard let out = output.baseAddress else {
                count = 0
                return
            }
            chunk.samples.withUnsafeBufferPointer { input in
                guard let base = input.baseAddress else {
                    return
                }
                vDSP_vclr(out, 1, vDSP_Length(frames))
                for channel in 0 ..< channels {
                    vDSP_vadd(base + channel, vDSP_Stride(channels), out, 1, out, 1, vDSP_Length(frames))
                }
                var scale = 1 / Float(channels)
                vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(frames))
            }
            count = frames
        }
    }
}
