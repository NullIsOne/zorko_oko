import Foundation
import Testing
import ZorkoCore
import ZvonkoOutput
import ZvonkoTestSupport
@testable import ZvonkoKit

/// Вывод в звонок: выбор моста, подключение, когда устройство появилось, «звонок слушает».
@MainActor
@Suite struct AudioOutputControllerTests {
    /// По умолчанию — свой микрофон; пока плагина нет, «не установлен», звук никуда не уходит.
    @Test func ownMicrophoneByDefault() {
        let fixture = AudioFixture()
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let output = fixture.audio.output
        #expect(output.status.state == .missing)
        #expect(AudioViewModel(audio: fixture.audio).showsInstall)

        // Плагин поставили: на следующем тике вывод подключается.
        fixture.presentDevices = [ZvonkoIdentity.feedUID]
        output.tick()
        #expect(output.status.state == .sending)
        #expect(output.status.text == "«Zvonko Microphone» подключён · сейчас тишина")
        fixture.sink?.writeTone()
        output.tick()
        #expect(output.status.text == "Звук уходит в «Zvonko Microphone»")
    }

    /// Звук от источника доходит до вывода моно 48 кГц.
    @Test func sourceAudioReachesSink() async {
        let fixture = AudioFixture()
        fixture.presentDevices = [ZvonkoIdentity.feedUID]
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        fixture.last?.emit(.running)
        for index in 0 ..< 10 {
            fixture.last?.emit(SyntheticAudio.sine(sampleRate: 48000, channels: 2, startFrame: index * 960,
                                                   time: Double(index) * 0.02))
        }
        #expect(fixture.sink?.samples.count == 9600)
    }

    /// Мост BlackHole убран: сохранённый в старой версии выбор моста игнорируется, звук идёт в свой микрофон.
    @Test func oldBridgeSettingIsIgnored() {
        let fixture = AudioFixture()
        fixture.defaults.set("blackHole", forKey: "audio.bridge")
        fixture.presentDevices = [ZvonkoIdentity.feedUID]
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let model = AudioViewModel(audio: fixture.audio)
        fixture.sink?.writeTone()
        fixture.audio.output.tick()
        #expect(fixture.sink?.deviceName == ZvonkoIdentity.microphoneName)
        #expect(model.outputStatusText == "Звук уходит в «Zvonko Microphone»")
        #expect(model.callDeviceHint == "В звонке выберите микрофон «Zvonko Microphone»")
    }

    /// После перезапуска coreaudiod (его делает установщик плагина) AUHAL может умереть, а устройство остаётся:
    /// устройство не забирает кадры два тика подряд — переподключаемся.
    @Test func stalledDeviceReconnects() {
        let fixture = AudioFixture()
        fixture.presentDevices = [ZvonkoIdentity.feedUID]
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        let sink = fixture.sink
        fixture.audio.output.tick()
        #expect(sink?.disconnects == 0)

        sink?.pulling = false
        for _ in 0 ..< AudioOutputController.stallTicks + 1 {
            fixture.audio.output.tick()
        }
        #expect(sink?.disconnects == 1)
        #expect(sink?.isConnected == true)

        // Живое устройство не трогаем.
        sink?.pulling = true
        for _ in 0 ..< 5 {
            fixture.audio.output.tick()
        }
        #expect(sink?.disconnects == 1)
    }

    /// Звонок начал слушать «Zvonko Microphone» — приложение узнаёт (для индикатора записи).
    @Test func listenedChanges() {
        let fixture = AudioFixture()
        fixture.presentDevices = [ZvonkoIdentity.feedUID]
        fixture.audio.start()
        defer { fixture.audio.shutdown() }
        var reported: [Bool?] = []
        fixture.audio.output.onListenedChange = { reported.append($0) }
        fixture.sink?.writeTone()
        fixture.sink?.isListened = false
        fixture.audio.output.tick()
        fixture.sink?.isListened = true
        fixture.audio.output.tick()
        #expect(reported == [false, true])
        #expect(fixture.audio.output.status.text == "Звонок слушает «Zvonko Microphone»")
    }
}

/// Установка плагина: состояние по версиям и команда с одним запросом пароля.
@MainActor
@Suite struct MicPlugInInstallerTests {
    @Test func stateFromVersions() {
        #expect(MicPlugInInstaller.evaluate(bundled: "0.3 (1)", installed: nil, hasBundle: true) == .notInstalled)
        #expect(MicPlugInInstaller.evaluate(bundled: nil, installed: nil, hasBundle: false) == .notBundled)
        #expect(MicPlugInInstaller.evaluate(bundled: "0.3 (1)", installed: "0.3 (1)", hasBundle: true)
            == .installed(version: "0.3 (1)"))
        #expect(MicPlugInInstaller.evaluate(bundled: "0.3 (2)", installed: "0.3 (1)", hasBundle: true)
            == .outdated(installed: "0.3 (1)", bundled: "0.3 (2)"))
    }

    @Test func installScriptCopiesAndRestartsCoreAudio() {
        let script = MicPlugInInstaller.installScript(
            source: URL(fileURLWithPath: "/Applications/Zorko Oko's.app/Contents/Library/Audio/ZvonkoMicPlugIn.driver"),
            destination: URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/ZvonkoMicPlugIn.driver")
        )
        #expect(script.contains("/usr/bin/ditto '/Applications/Zorko Oko'\\''s.app/Contents/Library/Audio/ZvonkoMicPlugIn.driver'"))
        #expect(script.contains("chown -R root:wheel '/Library/Audio/Plug-Ins/HAL/ZvonkoMicPlugIn.driver'"))
        #expect(script.hasSuffix("(/usr/bin/killall coreaudiod || true)"))

        let apple = MicPlugInInstaller.appleScript("echo \"a\\b\"")
        #expect(apple.hasPrefix("do shell script \"echo \\\"a\\\\b\\\"\" with administrator privileges"))
    }

    @Test func versionFromBundle() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("zvonko-\(UUID().uuidString).driver")
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let info: NSDictionary = ["CFBundleShortVersionString": "0.3", "CFBundleVersion": "7"]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        #expect(MicPlugInInstaller.version(at: bundle) == "0.3 (7)")
    }

    /// Установка — одна привилегированная команда; после неё состояние перечитывается.
    @Test func installRunsOnePrivilegedCommand() async throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("ZvonkoMicPlugIn-\(UUID().uuidString).driver")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let scripts = ScriptLog()
        let installer = MicPlugInInstaller(bundledURL: bundle, installDirectory: URL(fileURLWithPath: "/nonexistent-zvonko"),
                                           deviceExists: { false }, runPrivileged: { scripts.append($0) },
                                           restartDelay: .zero)
        await installer.install()
        #expect(scripts.all.count == 1)
        #expect(scripts.all.first?.contains("ditto") == true)
        #expect(installer.activity == .idle)

        let failing = MicPlugInInstaller(bundledURL: bundle, installDirectory: URL(fileURLWithPath: "/nonexistent-zvonko"),
                                         deviceExists: { false },
                                         runPrivileged: { _ in
                                             throw MicPlugInInstaller.InstallError(message: "User canceled. (-128)")
                                         },
                                         restartDelay: .zero)
        await failing.install()
        #expect(failing.activity == .failed("Отменено"))
    }
}

final class ScriptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [String] = []

    var all: [String] { lock.withLock { scripts } }

    func append(_ script: String) {
        lock.withLock { scripts.append(script) }
    }
}
