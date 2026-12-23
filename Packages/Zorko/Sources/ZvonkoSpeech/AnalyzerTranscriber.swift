@preconcurrency import AVFAudio
import CoreMedia
import Foundation
import Speech

/// Распознаватель одного языка на `SpeechAnalyzer` (macOS 26), только на устройстве: звук никуда не уходит.
/// Модель языка качает `SpeechModelProviding` до запуска; если её всё же нет, `start()` бросает `modelMissing`.
/// По умолчанию — `DictationTranscriber`: на macOS 26 только он знает русский.
@available(macOS 26, *)
public final class AnalyzerTranscriber: SpeechTranscribing, @unchecked Sendable {
    /// Какой модуль Apple распознаёт.
    public enum Engine: Sendable {
        /// `SpeechTranscriber`: новая модель, длинная речь.
        case speech
        /// `DictationTranscriber`: модель диктовки, есть русский.
        case dictation
    }

    public let language: SpeechLanguage
    public let engine: Engine

    private let lock = NSLock()
    // Под `lock`.
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var format: AVAudioFormat?
    private var reader: Task<Void, Never>?

    public init(language: SpeechLanguage, engine: Engine = .dictation) {
        self.language = language
        self.engine = engine
    }

    public func start() async throws -> AsyncStream<TranscriptUpdate> {
        let locale = language.locale
        let module = makeModule(locale)
        guard await isSupported(locale) else {
            throw SpeechTranscriberError.unsupported(language)
        }
        guard await AssetInventory.status(forModules: [module]) == .installed else {
            throw SpeechTranscriberError.modelMissing(language)
        }
        // Резерв языка не снимается при остановке: иначе система со временем удалит скачанную модель.
        _ = try? await AssetInventory.reserve(locale: locale)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) ?? Self.inputFormat
        let analyzer = SpeechAnalyzer(modules: [module],
                                      options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse))
        let (audio, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let (output, continuation) = AsyncStream.makeStream(of: TranscriptUpdate.self)
        let language = language
        let reader = Task {
            await Self.read(module, language: language, into: continuation)
        }
        do {
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: audio)
        } catch {
            input.finish()
            reader.cancel()
            continuation.finish()
            throw SpeechTranscriberError.failed(error.localizedDescription)
        }
        lock.withLock {
            self.analyzer = analyzer
            self.input = input
            self.format = format
            converter = format == Self.inputFormat ? nil : AVAudioConverter(from: Self.inputFormat, to: format)
            self.reader = reader
        }
        return output
    }

    public func append(_ samples: [Float]) {
        lock.withLock {
            guard let input, let format, let buffer = Self.buffer(samples) else {
                return
            }
            if let converter {
                if let converted = Self.convert(buffer, with: converter, to: format) {
                    input.yield(AnalyzerInput(buffer: converted))
                }
            } else {
                input.yield(AnalyzerInput(buffer: buffer))
            }
        }
    }

    public func finishPhrase() {
        guard let analyzer = lock.withLock({ analyzer }) else {
            return
        }
        Task {
            try? await analyzer.finalize(through: nil)
        }
    }

    public func stop() async {
        let (analyzer, input, reader) = lock.withLock {
            defer {
                self.analyzer = nil
                self.input = nil
                self.reader = nil
                converter = nil
                format = nil
            }
            return (self.analyzer, self.input, self.reader)
        }
        input?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await reader?.value
    }

    /// Модуль диктовки для языка: им же проверяются и качаются модели (`DictationModels`).
    static func dictationModule(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [.volatileResults, .frequentFinalization],
                             attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// Формат звука на входе: `SpeechAudioFormat`.
    static let inputFormat: AVAudioFormat = {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SpeechAudioFormat.sampleRate,
                                         channels: 1, interleaved: false) else {
            preconditionFailure("16 кГц моно Float32 — стандартный формат")
        }
        return format
    }()

    /// Результат модуля → обновление: текст, слова со временем по звуку и средняя уверенность.
    static func update(text: AttributedString, isFinal: Bool, range: CMTimeRange,
                       language: SpeechLanguage) -> TranscriptUpdate {
        var words: [TranscriptWord] = []
        var confidences: [Double] = []
        for run in text.runs {
            if let confidence = run.transcriptionConfidence {
                confidences.append(confidence)
            }
            let piece = String(text[run.range].characters)
            let pieceWords = piece.split { $0.isWhitespace }.map(String.init)
            guard let timeRange = run.audioTimeRange, !pieceWords.isEmpty else {
                continue
            }
            let start = CMTimeGetSeconds(timeRange.start), end = CMTimeGetSeconds(CMTimeRangeGetEnd(timeRange))
            let step = (end - start) / Double(pieceWords.count)
            for (index, word) in pieceWords.enumerated() {
                words.append(TranscriptWord(text: word, start: start + step * Double(index),
                                            end: start + step * Double(index + 1)))
            }
        }
        let plain = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        let confidence = confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count)
        return TranscriptUpdate(text: plain, isFinal: isFinal, language: language, words: words, confidence: confidence,
                                audioEnd: CMTimeGetSeconds(CMTimeRangeGetEnd(range)))
    }
}

// MARK: - Private

@available(macOS 26, *)
private extension AnalyzerTranscriber {
    func makeModule(_ locale: Locale) -> any SpeechModule {
        switch engine {
        case .speech:
            SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                              attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        case .dictation:
            Self.dictationModule(locale)
        }
    }

    func isSupported(_ locale: Locale) async -> Bool {
        switch engine {
        case .speech: await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil
        case .dictation: await DictationTranscriber.supportedLocale(equivalentTo: locale) != nil
        }
    }

    static func read(_ module: any SpeechModule, language: SpeechLanguage,
                     into continuation: AsyncStream<TranscriptUpdate>.Continuation) async {
        defer { continuation.finish() }
        do {
            if let transcriber = module as? SpeechTranscriber {
                for try await result in transcriber.results {
                    continuation.yield(update(text: result.text, isFinal: result.isFinal, range: result.range,
                                              language: language))
                }
            } else if let dictation = module as? DictationTranscriber {
                for try await result in dictation.results {
                    continuation.yield(update(text: result.text, isFinal: result.isFinal, range: result.range,
                                              language: language))
                }
            }
        } catch {
            // Поток результатов оборвался (остановили или ошибка модели): новых обновлений не будет.
        }
    }

    static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress, let channel = buffer.floatChannelData?[0] {
                channel.update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    /// Пересчёт формата; конвертер держит хвост между кусками.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
