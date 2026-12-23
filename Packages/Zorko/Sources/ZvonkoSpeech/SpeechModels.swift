import Foundation
import Speech

/// Почему модель распознавания не скачалась.
public enum SpeechModelError: Error, Equatable, Sendable {
    /// Распознавание этого языка на устройстве не поддерживается.
    case unsupported(SpeechLanguage)
    /// Нет сети.
    case offline
    /// Мало места на диске.
    case noSpace
    /// Другая ошибка загрузки.
    case failed(String)
}

/// Модели распознавания на устройстве: проверить, что они есть, и скачать недостающие. Скачивается только модель;
/// звук никуда не уходит.
public protocol SpeechModelProviding: Sendable {
    /// Языки, модели которых ещё нет на устройстве; пусто — всё готово. Бросает `SpeechModelError.unsupported`.
    func missing(_ languages: [SpeechLanguage]) async throws -> [SpeechLanguage]
    /// Скачать модели: поток долей 0…1 заканчивается, когда всё установлено, или бросает `SpeechModelError`.
    /// Перестали читать поток — загрузку больше не ждут (система может докачать сама).
    func download(_ languages: [SpeechLanguage]) -> AsyncThrowingStream<Double, any Error>
}

/// Настоящие модели для приложения.
public enum SpeechModels {
    /// Модели диктовки (`DictationTranscriber`) через `AssetInventory`; ниже macOS 26 распознавания нет.
    public static func live() -> any SpeechModelProviding {
        if #available(macOS 26, *) {
            return DictationModels()
        }
        return UnavailableModels()
    }

    /// Ошибка загрузки → понятная причина: нет сети, нет места или текст системы.
    public static func reason(_ error: any Error) -> SpeechModelError {
        if let modelError = error as? SpeechModelError {
            return modelError
        }
        var current: NSError? = error as NSError
        while let nsError = current {
            if nsError.domain == NSURLErrorDomain, offlineCodes.contains(nsError.code) {
                return .offline
            }
            if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError)
                || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC)) {
                return .noSpace
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .failed(error.localizedDescription)
    }
}

/// Модели `DictationTranscriber` (macOS 26): тот же модуль и настройки, что у `AnalyzerTranscriber(.dictation)`.
@available(macOS 26, *)
public struct DictationModels: SpeechModelProviding {
    public init() {}

    public func missing(_ languages: [SpeechLanguage]) async throws -> [SpeechLanguage] {
        var result: [SpeechLanguage] = []
        for language in languages {
            switch await AssetInventory.status(forModules: [AnalyzerTranscriber.dictationModule(language.locale)]) {
            case .installed: break
            case .unsupported: throw SpeechModelError.unsupported(language)
            default: result.append(language)
            }
        }
        return result
    }

    public func download(_ languages: [SpeechLanguage]) -> AsyncThrowingStream<Double, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Double.self)
        let work = Task {
            do {
                let modules = languages.map { AnalyzerTranscriber.dictationModule($0.locale) }
                guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else {
                    continuation.yield(1)
                    continuation.finish()
                    return
                }
                let observation = request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { progress, _ in
                    continuation.yield(progress.fractionCompleted)
                }
                defer { observation.invalidate() }
                try await request.downloadAndInstall()
                // Первая попытка могла закончиться без установки (система докачает позже): проверяем.
                let left = try await missing(languages)
                if left.isEmpty {
                    continuation.yield(1)
                    continuation.finish()
                } else {
                    continuation.finish(throwing: SpeechModelError.failed("модель не установилась"))
                }
            } catch {
                continuation.finish(throwing: SpeechModels.reason(error))
            }
        }
        continuation.onTermination = { _ in work.cancel() }
        return stream
    }
}

/// Распознавания нет (macOS ниже 26).
struct UnavailableModels: SpeechModelProviding {
    func missing(_ languages: [SpeechLanguage]) async throws -> [SpeechLanguage] {
        throw SpeechModelError.unsupported(languages.first ?? .russian)
    }

    func download(_ languages: [SpeechLanguage]) -> AsyncThrowingStream<Double, any Error> {
        AsyncThrowingStream { $0.finish(throwing: SpeechModelError.unsupported(languages.first ?? .russian)) }
    }
}

// MARK: - Private

private extension SpeechModels {
    static let offlineCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
        NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
        NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed
    ]
}
