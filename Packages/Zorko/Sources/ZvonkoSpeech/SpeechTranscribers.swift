import Foundation

/// Настоящие распознаватели для приложения.
public enum SpeechTranscribers {
    /// Распознаватель одного языка на устройстве. Ниже macOS 26 распознавание не поддерживается.
    public static func single(_ language: SpeechLanguage) -> any SpeechTranscribing {
        if #available(macOS 26, *) {
            return AnalyzerTranscriber(language: language)
        }
        return UnavailableTranscriber(language: language)
    }

    /// Автоопределение ru/en: два распознавателя на один звук.
    public static func bilingual() -> any SpeechTranscribing {
        BilingualTranscriber(russian: single(.russian), english: single(.english))
    }
}

/// Распознавания нет (macOS ниже 26): `start()` сразу бросает.
final class UnavailableTranscriber: SpeechTranscribing {
    let language: SpeechLanguage

    init(language: SpeechLanguage) {
        self.language = language
    }

    func start() async throws -> AsyncStream<TranscriptUpdate> {
        throw SpeechTranscriberError.unsupported(language)
    }

    func append(_: [Float]) {}

    func finishPhrase() {}

    func stop() async {}
}
