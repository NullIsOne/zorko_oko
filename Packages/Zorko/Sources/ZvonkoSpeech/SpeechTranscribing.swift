import Foundation

/// Формат звука для распознавания.
public enum SpeechAudioFormat {
    /// Моно Float32 16 кГц.
    public static let sampleRate: Double = 16000
}

/// Почему распознавание не началось.
public enum SpeechTranscriberError: Error, Equatable, Sendable {
    /// Нет разрешения «Распознавание речи».
    case notAuthorized
    /// Распознавание этого языка на устройстве не поддерживается.
    case unsupported(SpeechLanguage)
    /// Языковая модель не скачана (`SpeechModelProviding` не успел или не смог).
    case modelMissing(SpeechLanguage)
    /// Распознаватель вернул ошибку.
    case failed(String)
}

/// Распознаватель речи: звук 16 кГц моно на входе, поток `TranscriptUpdate` на выходе. Только на устройстве:
/// звук никуда не уходит.
public protocol SpeechTranscribing: AnyObject, Sendable {
    /// Начать распознавание. Поток идёт до `stop()`; бросает `SpeechTranscriberError`, если начать нельзя.
    func start() async throws -> AsyncStream<TranscriptUpdate>
    /// Кусок звука (`SpeechAudioFormat`). С любого потока, не блокирует.
    func append(_ samples: [Float])
    /// Разрыв звука (сменился или пропал микрофон): закончить текущую фразу, не дожидаясь паузы. С любого потока.
    func finishPhrase()
    /// Остановить и закрыть поток обновлений.
    func stop() async
}
