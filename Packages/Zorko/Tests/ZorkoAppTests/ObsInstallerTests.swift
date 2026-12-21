import Foundation
import Testing
import ZorkoCore
@testable import ZorkoApp

/// Установка OBS одной кнопкой: выбор шага, разбор состояния расширения, проверка суммы.
@MainActor
@Suite struct ObsInstallerTests {
    typealias Facts = ObsInstaller.Facts

    @Test func stepSelection() {
        // Ничего нет — установить.
        #expect(ObsInstaller.step(for: Facts(installed: false, running: false, cameraExtension: .absent, cameraFound: false))
            == .install)
        // Есть OBS, не запущен — открыть.
        #expect(ObsInstaller.step(for: Facts(installed: true, running: false, cameraExtension: .absent, cameraFound: false))
            == .open)
        // Запущен, расширения нет — нажать «Запустить виртуальную камеру».
        #expect(ObsInstaller.step(for: Facts(installed: true, running: true, cameraExtension: .absent, cameraFound: false))
            == .startVirtualCamera)
        // Расширение ждёт одобрения — Системные настройки.
        #expect(ObsInstaller.step(for: Facts(installed: true, running: true, cameraExtension: .waitingForUser,
                                             cameraFound: false)) == .approveExtension)
        // Камера уже есть (OBS стоял раньше) — сразу готово.
        #expect(ObsInstaller.step(for: Facts(installed: true, running: false, cameraExtension: .enabled, cameraFound: true))
            == .done)
    }

    @Test func parsesSystemExtensions() {
        let enabled = """
        *\t*\t2MMRE5MTB8\tcom.obsproject.obs-studio.mac-camera-extension (30.0.2/7160081382)\tname\t[activated enabled]
        """
        let waiting = """
        \t*\t2MMRE5MTB8\tcom.obsproject.obs-studio.mac-camera-extension (33.0.3/1)\tname\t[activated waiting for user]
        """
        #expect(ObsInstaller.parseExtensions(enabled) == .enabled)
        #expect(ObsInstaller.parseExtensions(waiting) == .waitingForUser)
        #expect(ObsInstaller.parseExtensions("0 extension(s)") == .absent)
    }

    static func release(for content: String) throws -> ObsInstaller.Release {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("obs-sum-\(UUID().uuidString)")
        try Data(content.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return ObsInstaller.Release(version: "33.0.3", url: URL(fileURLWithPath: "/OBS.dmg"),
                                    sha256: try VerifiedDownload.sha256(of: file))
    }

    static func fake(_ content: String) -> @Sendable (URL) async throws -> URL {
        { _ in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("obs-\(UUID().uuidString).dmg")
            try Data(content.utf8).write(to: file)
            return file
        }
    }

    /// Сумма совпала — ставим из dmg, «Установка завершена».
    @Test func installsVerifiedImage() async throws {
        let installs = Counter()
        let installer = ObsInstaller(release: try Self.release(for: "dmg"),
                                     readFacts: { Facts(installed: installs.value > 0, running: false, cameraExtension: .absent,
                                                        cameraFound: false) },
                                     fetch: Self.fake("dmg"), installApp: { _ in installs.increment() })
        await installer.install()
        #expect(installs.value == 1)
        #expect(installer.activity == .done("Установка завершена. Откройте OBS."))
        #expect(installer.step == .open)
    }

    /// Сумма не совпала — ничего не ставим, понятная ошибка.
    @Test func rejectsWrongChecksum() async throws {
        let installs = Counter()
        let installer = ObsInstaller(release: try Self.release(for: "настоящий"),
                                     readFacts: { Facts(installed: false, running: false, cameraExtension: .absent,
                                                        cameraFound: false) },
                                     fetch: Self.fake("подменённый"), installApp: { _ in installs.increment() })
        await installer.install()
        #expect(installs.value == 0)
        #expect(installer.activity == .failed("Скачанный файл не совпал с ожидаемым (контрольная сумма) — установка отменена."))
    }

    /// Релиз — официальный dmg для Apple Silicon с GitHub obsproject/obs-studio.
    @Test func releaseFromGitHub() {
        #expect(ObsInstaller.release.url.absoluteString.hasPrefix("https://github.com/obsproject/obs-studio/releases/download/"))
        #expect(ObsInstaller.release.url.lastPathComponent.hasSuffix("macOS-Apple.dmg"))
        #expect(ObsInstaller.release.sha256.count == 64)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}
