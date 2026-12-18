import Foundation
import Observation
import os
import ZorkoCore

/// Установка, обновление и удаление HAL-плагина «Zvonko Microphone». Плагин лежит внутри приложения
/// (`Contents/Library/Audio/ZvonkoMicPlugIn.driver`), ставится в `/Library/Audio/Plug-Ins/HAL` и начинает
/// работать после перезапуска coreaudiod. Всё это — одна команда с одним запросом пароля администратора.
@MainActor @Observable
public final class MicPlugInInstaller {
    public enum State: Sendable, Equatable {
        /// В сборке приложения плагина нет.
        case notBundled
        case notInstalled
        case installed(version: String)
        /// Установлена другая версия, чем в приложении.
        case outdated(installed: String, bundled: String)
    }

    public enum Activity: Sendable, Equatable {
        case idle
        case working(String)
        case failed(String)
    }

    nonisolated public static let bundleName = "ZvonkoMicPlugIn.driver"
    nonisolated public static let installDirectory = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL")

    public private(set) var state: State = .notInstalled
    public private(set) var activity: Activity = .idle
    /// coreaudiod загрузил плагин: в системе есть «Zvonko Microphone».
    public private(set) var deviceLoaded = false

    @ObservationIgnored private let bundledURL: URL?
    @ObservationIgnored private let installedURL: URL
    @ObservationIgnored private let deviceExists: () -> Bool
    @ObservationIgnored private let runPrivileged: @Sendable (String) async throws -> Void
    @ObservationIgnored private let restartDelay: Duration

    /// Пути, проверка устройства и запуск с правами администратора подменяются в тестах.
    public init(bundledURL: URL? = MicPlugInInstaller.defaultBundledURL,
                installDirectory: URL = MicPlugInInstaller.installDirectory,
                deviceExists: @escaping () -> Bool = { AudioHAL.deviceID(forUID: ZvonkoIdentity.microphoneUID) != nil },
                runPrivileged: @escaping @Sendable (String) async throws -> Void = MicPlugInInstaller.runAsAdministrator,
                restartDelay: Duration = .seconds(3)) {
        self.bundledURL = bundledURL
        self.installedURL = installDirectory.appendingPathComponent(Self.bundleName)
        self.deviceExists = deviceExists
        self.runPrivileged = runPrivileged
        self.restartDelay = restartDelay
        refresh()
    }

    nonisolated public static var defaultBundledURL: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/Audio/\(bundleName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func refresh() {
        state = Self.evaluate(bundled: bundledURL.flatMap(Self.version), installed: Self.version(at: installedURL),
                              hasBundle: bundledURL != nil)
        deviceLoaded = deviceExists()
    }

    /// Поставить или обновить: копия, владелец root, перезапуск coreaudiod.
    public func install() async {
        guard let bundledURL else {
            activity = .failed("В этой сборке нет плагина")
            return
        }
        await run(Self.installScript(source: bundledURL, destination: installedURL), title: "Установка…")
    }

    public func uninstall() async {
        await run(Self.uninstallScript(destination: installedURL), title: "Удаление…")
    }

    // MARK: - Логика без системы (для тестов)

    nonisolated public static func evaluate(bundled: String?, installed: String?, hasBundle: Bool) -> State {
        guard let installed else {
            return hasBundle ? .notInstalled : .notBundled
        }
        if let bundled, bundled != installed {
            return .outdated(installed: installed, bundled: bundled)
        }
        return .installed(version: installed)
    }

    /// «0.3 (1)» из Info.plist бандла.
    nonisolated public static func version(at url: URL) -> String? {
        guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let short = info["CFBundleShortVersionString"] as? String
        else {
            return nil
        }
        let build = info["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    nonisolated public static func installScript(source: URL, destination: URL) -> String {
        let src = shellQuoted(source.path), dst = shellQuoted(destination.path)
        let dir = shellQuoted(destination.deletingLastPathComponent().path)
        return [
            "/bin/mkdir -p \(dir)",
            "/bin/rm -rf \(dst)",
            "/usr/bin/ditto \(src) \(dst)",
            "/usr/sbin/chown -R root:wheel \(dst)",
            restartCoreAudio,
        ].joined(separator: " && ")
    }

    nonisolated public static func uninstallScript(destination: URL) -> String {
        ["/bin/rm -rf \(shellQuoted(destination.path))", restartCoreAudio].joined(separator: " && ")
    }

    /// coreaudiod перезапускает launchd; звук на секунду пропадёт у всех приложений.
    nonisolated static let restartCoreAudio = "(/usr/bin/killall coreaudiod || true)"

    nonisolated public static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `do shell script … with administrator privileges`: macOS сама спросит пароль.
    nonisolated public static func appleScript(_ shell: String) -> String {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\" with administrator privileges "
            + "with prompt \"Zorko Oko устанавливает звуковые компоненты (\(ZvonkoIdentity.microphoneName)).\""
    }

    /// Запуск через osascript: один запрос пароля на всю команду.
    nonisolated public static func runAsAdministrator(_ shell: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript(shell)]
            let errors = Pipe()
            process.standardError = errors
            process.terminationHandler = { process in
                if process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    continuation.resume(throwing: InstallError(message: message))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    public struct InstallError: LocalizedError {
        public let message: String

        /// Пользователь нажал «Отменить» в запросе пароля.
        public var isCancelled: Bool { message.contains("-128") }

        public var errorDescription: String? {
            isCancelled ? "Отменено" : message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

// MARK: - Private

private extension MicPlugInInstaller {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "audio")

    func run(_ shell: String, title: String) async {
        activity = .working(title)
        do {
            try await runPrivileged(shell)
            // coreaudiod поднимается пару секунд, потом устройство появляется (или нет — риск подписи).
            try? await Task.sleep(for: restartDelay)
            activity = .idle
        } catch {
            Self.log.error("plug-in install: \(error.localizedDescription, privacy: .public)")
            activity = .failed(error.localizedDescription)
        }
        refresh()
    }
}
