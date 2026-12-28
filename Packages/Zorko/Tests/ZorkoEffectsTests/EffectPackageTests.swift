import Foundation
import Testing
@testable import ZorkoEffects

@Suite struct EffectPackageTests {
    let registry = EffectFormatRegistry([ToneFormat()])

    /// Архив с описанием «тона» и ещё одним файлом.
    func archive(extra path: String, data: Data = Data("x".utf8)) throws -> Data {
        let package = try EffectPackage.open(toneFile("0.1"), registry: registry).package
        return try ZipArchive.write([
            .init(path: EffectDescription.fileName, data: try EffectDescription.encode(package.effect)),
            .init(path: "value.tone", data: Data("0.1".utf8)),
            .init(path: path, data: data),
        ])
    }

    @Test(arguments: ["../evil.tone", "/etc/evil.tone", "a/../../evil.tone", "a\\evil.tone", ".hidden.tone", "a//b.tone", "~/a:b.tone"])
    func unsafePathIsRejected(path: String) throws {
        let data = try archive(extra: path)
        #expect(throws: EffectError.unsafePath(path)) {
            try EffectPackage(archive: data, registry: registry)
        }
    }

    @Test func foreignFileTypeIsRejected() throws {
        let data = try archive(extra: "run.sh")
        #expect(throws: EffectError.forbiddenFile("run.sh")) {
            try EffectPackage(archive: data, registry: registry)
        }
    }

    /// Размер — по сумме распакованных файлов, до распаковки: хорошо сжатый архив не обходит предел.
    @Test func sizeIsLimited() throws {
        let data = try archive(extra: "big.tone", data: Data(count: 3 << 20))
        #expect(data.count < 1 << 20)
        #expect(throws: EffectError.tooLarge(limitMegabytes: 2)) {
            try EffectPackage(archive: data, registry: registry, limit: 2 << 20)
        }
        #expect(try EffectPackage(archive: data, registry: registry).files.count == 2)
    }

    @Test func fileOnDiskIsLimitedBeforeReading() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString).zorkoeffect")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        // Разреженный файл: места на диске не занимает.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(EffectPackage.maximumSize + 1))
        try handle.close()
        #expect(throws: EffectError.tooLarge(limitMegabytes: 50)) {
            try EffectPackage.open(url, registry: registry)
        }
        #expect(throws: EffectError.unreadable) {
            try EffectPackage.open(url.appendingPathExtension("нет"), registry: registry)
        }
    }

    @Test func missingFilesAreReported() throws {
        let noDescription = try ZipArchive.write([.init(path: "value.tone", data: Data("1".utf8))])
        #expect(throws: EffectError.missingFile("effect.json")) {
            try EffectPackage(archive: noDescription, registry: registry)
        }
        var package = try EffectPackage.open(toneFile("0.1"), registry: registry).package
        package.files = [:]
        #expect(throws: EffectError.missingFile("value.tone")) { try package.load(registry) }
        #expect(throws: EffectError.missingFile("value.tone")) { try package.archive() }
    }

    /// Испорченный архив — ошибка на любом обрезанном или изменённом байте, без падений.
    @Test func damagedArchiveNeverCrashes() throws {
        let data = try archive(extra: "more.tone", data: Data(repeating: 7, count: 500))
        for length in 0 ..< data.count {
            #expect(throws: (any Error).self) {
                try EffectPackage(archive: data.prefix(length), registry: registry)
            }
        }
        for index in data.indices {
            var broken = data
            broken[index] ^= 0xFF
            _ = try? EffectPackage(archive: broken, registry: registry)
        }
        #expect(throws: EffectError.damagedPackage) {
            try EffectPackage(archive: Data("это не zip".utf8), registry: registry)
        }
    }

    /// Имена, которые на диске macOS совпадут.
    @Test func duplicatesAreRejected() throws {
        let data = try archive(extra: "VALUE.tone")
        #expect(throws: EffectError.damagedPackage) {
            try EffectPackage(archive: data, registry: registry)
        }
    }

    /// Архив, собранный системным `zip` (Finder и Терминал), читается; служебные файлы macOS пропускаются.
    @Test func readsSystemZip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = try EffectPackage.open(toneFile("0.1"), registry: registry).package
        try EffectDescription.encode(package.effect).write(to: folder.appendingPathComponent("effect.json"))
        try Data("0.1".utf8).write(to: folder.appendingPathComponent("value.tone"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("__MACOSX/junk"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        process.arguments = ["-qr", "out.zip", "effect.json", "value.tone", "__MACOSX"]
        try process.run()
        process.waitUntilExit()
        let data = try Data(contentsOf: folder.appendingPathComponent("out.zip"))
        #expect(try EffectPackage(archive: data, registry: registry) == package)
    }

    /// Наш архив читает системный `unzip`.
    @Test func systemUnzipReadsOurArchive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString).zip")
        try archive(extra: "папка/файл.tone", data: Data(repeating: 65, count: 4096)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-tq", url.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}

@Suite struct EffectDescriptionTests {
    func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    @Test func roundTrip() throws {
        let leaf = CustomEffect(name: "Тон", area: .background,
                                content: .format(.init(id: "test.tone", version: 3, parameters: ["scale": 0.5], files: ["tone": "a.tone"])))
        let effect = CustomEffect(name: "Набор", area: .person, content: .group([leaf, leaf]))
        #expect(try EffectDescription.decode(try EffectDescription.encode(effect)) == effect)
    }

    /// Файл без версии (написан руками): недостающие id и имя появляются, область — весь кадр.
    @Test func migratesFileWithoutVersion() throws {
        let effect = try EffectDescription.decode(json(#"{"format": "test.tone", "files": {"tone": "a.tone"}}"#))
        #expect(effect.name == "Эффект")
        #expect(effect.area == .frame)
        #expect(effect.references == [.init(id: "test.tone", version: 1, files: ["tone": "a.tone"])])
    }

    /// Шаги идут по порядку, начиная с версии файла.
    @Test func migrationStepsRunInOrder() throws {
        let steps: [Int: EffectDescription.Migration] = [
            0: { $0["log"] = "0" },
            1: { $0["log"] = ($0["log"] as? String ?? "") + "1" },
            2: { $0["log"] = ($0["log"] as? String ?? "") + "2" },
        ]
        #expect(try EffectDescription.migrate([:], to: 3, migrations: steps)["log"] as? String == "012")
        let fromSecond = try EffectDescription.migrate(["version": 2], to: 3, migrations: steps)
        #expect(fromSecond["log"] as? String == "2")
        #expect(fromSecond["version"] as? Int == 3)
    }

    @Test func badDescriptions() {
        #expect(throws: EffectError.newerVersion) {
            try EffectDescription.decode(json(#"{"version": 99}"#))
        }
        #expect(throws: EffectError.damagedDescription("это не JSON")) {
            try EffectDescription.decode(json("{"))
        }
        #expect(throws: EffectError.damagedDescription("неверная версия")) {
            try EffectDescription.decode(json(#"{"version": "два"}"#))
        }
        #expect(throws: EffectError.damagedDescription("нет поля «format»")) {
            try EffectDescription.decode(json(#"{"version": 1, "name": "a"}"#))
        }
        #expect(throws: EffectError.damagedDescription("неверное поле «area»")) {
            try EffectDescription.decode(json(#"{"version": 1, "name": "a", "area": "луна", "format": "x"}"#))
        }
    }
}
