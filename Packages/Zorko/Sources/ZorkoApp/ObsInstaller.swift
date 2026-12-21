import AppKit
import Foundation
import Observation
import os
import ZorkoCore
import ZvonkoKit

/// Мост картинки через OBS Virtual Camera: установка OBS одной кнопкой и пошаговое включение камеры в мастере.
/// OBS — официальный dmg для Apple Silicon из релиза obsproject/obs-studio на GitHub, сумма SHA-256 — из того же
/// релиза. Каждый шаг проверяется сам: мастер видит, что OBS установлен, открыт, расширение камеры включено
/// и «OBS Virtual Camera» появилась.
@MainActor @Observable
public final class ObsInstaller {
    public struct Release: Sendable, Equatable {
        public let version: String
        public let url: URL
        public let sha256: String
    }

    /// Релиз obsproject/obs-studio 33.0.3, файл OBS-Studio-33.0.3-macOS-Apple.dmg (сумма из релиза на GitHub).
    nonisolated public static let release = Release(
        version: "33.0.3",
        url: URL(string: "https://github.com/obsproject/obs-studio/releases/download/33.0.3/OBS-Studio-33.0.3-macOS-Apple.dmg")
            ?? URL(fileURLWithPath: "/"),
        sha256: "92212873b6f84c54285203cac3f846590ac00dfad76b312cf266100ff5edf0c8"
    )

    nonisolated public static let appURL = URL(fileURLWithPath: "/Applications/OBS.app")
    nonisolated public static let bundleID = "com.obsproject.obs-studio"
    nonisolated public static let cameraExtensionID = "com.obsproject.obs-studio.mac-camera-extension"

    /// Что сейчас нужно сделать пользователю.
    public enum Step: Sendable, Equatable {
        case install
        case open
        case startVirtualCamera
        case approveExtension
        case done
    }

    /// Состояние расширения камеры OBS по `systemextensionsctl list`.
    public enum ExtensionState: Sendable, Equatable {
        case absent
        case waitingForUser
        case enabled
    }

    public struct Facts: Sendable, Equatable {
        public var installed: Bool
        public var running: Bool
        public var cameraExtension: ExtensionState
        public var cameraFound: Bool

        public init(installed: Bool, running: Bool, cameraExtension: ExtensionState, cameraFound: Bool) {
            self.installed = installed
            self.running = running
            self.cameraExtension = cameraExtension
            self.cameraFound = cameraFound
        }
    }

    public enum Activity: Sendable, Equatable {
        case idle
        case working(String)
        case done(String)
        case failed(String)
    }

    public private(set) var facts = Facts(installed: false, running: false, cameraExtension: .absent, cameraFound: false)
    public private(set) var activity: Activity = .idle

    @ObservationIgnored private let release: Release
    @ObservationIgnored private let readFacts: @Sendable () async -> Facts
    @ObservationIgnored private let fetch: @Sendable (URL) async throws -> URL
    @ObservationIgnored private let installApp: @Sendable (URL) async throws -> Void

    /// Всё системное подменяется в тестах: факты, сеть и установка из dmg.
    public init(release: Release = ObsInstaller.release,
                readFacts: @escaping @Sendable () async -> Facts,
                fetch: @escaping @Sendable (URL) async throws -> URL = VerifiedDownload.fetchWithURLSession,
                installApp: @escaping @Sendable (URL) async throws -> Void = ObsInstaller.installFromDiskImage) {
        self.release = release
        self.readFacts = readFacts
        self.fetch = fetch
        self.installApp = installApp
    }

    /// Факты по настоящей системе; `cameraFound` — нашёл ли вывод «OBS Virtual Camera».
    nonisolated public static func liveFacts(cameraFound: @escaping @Sendable () async -> Bool) -> @Sendable () async -> Facts {
        {
            let running = await MainActor.run {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty == false
            }
            return Facts(installed: FileManager.default.fileExists(atPath: appURL.path),
                         running: running,
                         cameraExtension: parseExtensions(await systemExtensionsList()),
                         cameraFound: await cameraFound())
        }
    }

    public var step: Step { Self.step(for: facts) }

    /// Выбор шага: камера уже есть — готово; иначе по порядку установка, запуск OBS, кнопка камеры, одобрение.
    nonisolated public static func step(for facts: Facts) -> Step {
        if facts.cameraFound {
            return .done
        }
        guard facts.installed else {
            return .install
        }
        switch facts.cameraExtension {
        case .waitingForUser:
            return .approveExtension
        case .enabled:
            // Расширение включено, а камеры нет: OBS должен хотя бы раз запустить виртуальную камеру.
            return facts.running ? .startVirtualCamera : .open
        case .absent:
            return facts.running ? .startVirtualCamera : .open
        }
    }

    public var stepText: String {
        switch activity {
        case .working(let title), .done(let title), .failed(let title):
            return title
        case .idle:
            break
        }
        switch step {
        case .install: return "OBS не установлен. Zorko Oko скачает его с официального GitHub и поставит в «Программы»."
        case .open: return "OBS установлен. Откройте его."
        case .startVirtualCamera: return "В OBS нажмите «Запустить виртуальную камеру» (справа внизу)."
        case .approveExtension:
            return "Одобрите расширение камеры OBS: Системные настройки → Основные → Объекты входа и расширения → Расширения камеры."
        case .done: return "OBS Virtual Camera найдена, кадры уходят"
        }
    }

    public var actionTitle: String? {
        switch step {
        case .install: "Установить OBS"
        case .open: "Открыть OBS"
        case .startVirtualCamera: "Открыть OBS"
        case .approveExtension: "Открыть настройки"
        case .done: nil
        }
    }

    public var isBusy: Bool {
        if case .working = activity {
            return true
        }
        return false
    }

    public func refresh() async {
        let newFacts = await readFacts()
        if newFacts != facts {
            facts = newFacts
        }
    }

    /// Действие текущего шага.
    public func performAction() {
        switch step {
        case .install:
            Task { await install() }
        case .open, .startVirtualCamera:
            NSWorkspace.shared.open(Self.appURL)
        case .approveExtension:
            NSWorkspace.shared.open(Self.extensionSettingsURL)
        case .done:
            break
        }
    }

    /// Скачать, проверить сумму, поставить в «Программы».
    public func install() async {
        activity = .working("Скачивание OBS \(release.version)…")
        let image: URL
        do {
            image = try await VerifiedDownload.download(release.url, sha256: release.sha256, fetch: fetch)
        } catch {
            Self.log.error("OBS download: \(error.localizedDescription, privacy: .public)")
            activity = .failed(error.localizedDescription)
            return
        }
        defer { try? FileManager.default.removeItem(at: image) }
        activity = .working("Установка OBS…")
        do {
            try await installApp(image)
        } catch {
            Self.log.error("OBS install: \(error.localizedDescription, privacy: .public)")
            activity = .failed("Не получилось установить OBS: \(error.localizedDescription)")
            return
        }
        await refresh()
        activity = .done("Установка завершена. Откройте OBS.")
    }

    nonisolated public static let extensionSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    /// Строки `systemextensionsctl list` → состояние расширения камеры OBS.
    nonisolated public static func parseExtensions(_ output: String) -> ExtensionState {
        guard let line = output.split(separator: "\n").first(where: { $0.contains(cameraExtensionID) }) else {
            return .absent
        }
        if line.contains("[activated enabled]") {
            return .enabled
        }
        return .waitingForUser
    }

    /// dmg → смонтировать без окна → скопировать OBS.app в /Applications (с паролем, только если без него нельзя)
    /// → отмонтировать.
    nonisolated public static func installFromDiskImage(_ image: URL) async throws {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("obs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try await run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-mountpoint", mount.path])
        defer {
            Task { try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"]) }
        }
        let source = mount.appendingPathComponent("OBS.app")
        do {
            try await run("/usr/bin/ditto", [source.path, appURL.path])
        } catch {
            try await MicPlugInInstaller.runAsAdministrator(
                "/usr/bin/ditto \(MicPlugInInstaller.shellQuoted(source.path)) \(MicPlugInInstaller.shellQuoted(appURL.path))"
            )
        }
    }
}

// MARK: - Private

private extension ObsInstaller {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "sink")

    struct CommandError: LocalizedError {
        let message: String

        var errorDescription: String? { message }
    }

    nonisolated static func systemExtensionsList() async -> String {
        (try? await output("/usr/bin/systemextensionsctl", ["list"])) ?? ""
    }

    nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        _ = try await output(tool, arguments)
    }

    nonisolated static func output(_ tool: String, _ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { process in
                let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if process.terminationStatus == 0 {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(throwing: CommandError(message: text.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
