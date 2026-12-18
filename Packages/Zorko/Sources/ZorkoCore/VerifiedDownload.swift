import CryptoKit
import Foundation

/// Скачивание установщика стороннего компонента (OBS) с проверкой SHA-256: ставим только тот файл,
/// сумму которого знаем заранее. Сетевая часть подменяется в тестах (`fetch`).
public enum VerifiedDownload {
    public enum Failure: LocalizedError, Equatable {
        /// Нет сети или сервер не ответил.
        case network(String)
        /// Скачалось не то: сумма не совпала.
        case checksumMismatch(expected: String, actual: String)

        public var errorDescription: String? {
            switch self {
            case .network(let message):
                "Не удалось скачать: \(message). Проверьте подключение к интернету и попробуйте снова."
            case .checksumMismatch:
                "Скачанный файл не совпал с ожидаемым (контрольная сумма) — установка отменена."
            }
        }
    }

    /// Скачать во временный файл (URLSession).
    public static func fetchWithURLSession(_ url: URL) async throws -> URL {
        do {
            let (location, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                throw Failure.network("сервер ответил \(http.statusCode)")
            }
            // Временный файл URLSession удаляется после возврата — переносим к себе.
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: location, to: destination)
            return destination
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.network(error.localizedDescription)
        }
    }

    /// Скачать и проверить сумму. При несовпадении файл удаляется.
    public static func download(_ url: URL, sha256 expected: String,
                                fetch: (URL) async throws -> URL = fetchWithURLSession) async throws -> URL {
        let file: URL
        do {
            file = try await fetch(url)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        let actual = try sha256(of: file)
        guard actual == expected.lowercased() else {
            try? FileManager.default.removeItem(at: file)
            throw Failure.checksumMismatch(expected: expected, actual: actual)
        }
        return file
    }

    /// SHA-256 файла, строкой hex.
    public static func sha256(of file: URL) throws -> String {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
