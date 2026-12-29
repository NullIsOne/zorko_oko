import Foundation

/// Эффект целиком: описание и его файлы. Так он приходит из `.zorkoeffect` или из файла пользователя и так же
/// экспортируется.
public struct EffectPackage: Equatable, Sendable {
    public static let fileExtension = "zorkoeffect"
    /// Предел файла и суммы распакованных файлов.
    public static let maximumSize = 50 << 20

    public var effect: CustomEffect
    /// Путь внутри эффекта → данные.
    public var files: [String: Data]

    public init(effect: CustomEffect, files: [String: Data]) {
        self.effect = effect
        self.files = files
    }

    /// Прочитать файл с диска: `.zorkoeffect` или файл одного из форматов. Размер проверяется до чтения.
    /// `format` — каким форматом открыть файл, если подходят несколько.
    public static func open(_ url: URL, registry: EffectFormatRegistry, as format: String? = nil) throws
        -> (package: EffectPackage, loaded: LoadedEffect) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw EffectError.unreadable
        }
        guard size <= maximumSize else {
            throw EffectError.tooLarge(limitMegabytes: maximumSize >> 20)
        }
        guard let data = try? Data(contentsOf: url) else {
            throw EffectError.unreadable
        }
        return try open(EffectFile(name: url.lastPathComponent, data: data), registry: registry, as: format)
    }

    public static func open(_ file: EffectFile, registry: EffectFormatRegistry, as format: String? = nil) throws
        -> (package: EffectPackage, loaded: LoadedEffect) {
        let package: EffectPackage
        if file.type == fileExtension {
            package = try EffectPackage(archive: file.data, registry: registry)
        } else {
            let imported = try registry.importFile(file, as: format)
            package = EffectPackage(effect: imported.effect, files: imported.files)
        }
        return (package, try package.load(registry))
    }

    /// Содержимое `.zorkoeffect`: версия, размер, пути и типы файлов проверяются; лишние файлы — отказ.
    public init(archive: Data, registry: EffectFormatRegistry, limit: Int = EffectPackage.maximumSize) throws {
        guard archive.count <= limit else {
            throw EffectError.tooLarge(limitMegabytes: limit >> 20)
        }
        var files: [String: Data] = [:]
        for entry in try ZipArchive.read(archive, limit: limit) {
            guard Self.isSafe(entry.path) else {
                throw EffectError.unsafePath(entry.path)
            }
            // На диске macOS имена без учёта регистра: «A.cube» и «a.cube» затёрли бы друг друга.
            guard !files.keys.contains(where: { $0.caseInsensitiveCompare(entry.path) == .orderedSame }) else {
                throw EffectError.damagedPackage
            }
            files[entry.path] = entry.data
        }
        guard let description = files.removeValue(forKey: EffectDescription.fileName) else {
            throw EffectError.missingFile(EffectDescription.fileName)
        }
        let effect = try EffectDescription.decode(description)
        let types = try registry.resourceTypes(for: effect)
        for path in files.keys.sorted() where !types.contains((path as NSString).pathExtension.lowercased()) {
            throw EffectError.forbiddenFile(path)
        }
        self.init(effect: effect, files: files)
    }

    /// Проверить и загрузить эффект из памяти.
    public func load(_ registry: EffectFormatRegistry) throws -> LoadedEffect {
        try registry.load(effect) { path in
            guard let data = files[path] else {
                throw EffectError.missingFile(path)
            }
            return data
        }
    }

    /// Файл `.zorkoeffect`: описание и только те файлы, на которые оно ссылается.
    public func archive() throws -> Data {
        var entries = [ZipArchive.Entry(path: EffectDescription.fileName, data: try EffectDescription.encode(effect))]
        for path in effect.filePaths.sorted() {
            guard let data = files[path] else {
                throw EffectError.missingFile(path)
            }
            entries.append(.init(path: path, data: data))
        }
        guard entries.reduce(0, { $0 + $1.data.count }) <= Self.maximumSize else {
            throw EffectError.tooLarge(limitMegabytes: Self.maximumSize >> 20)
        }
        return try ZipArchive.write(entries)
    }

    /// Относительный путь без `..`, пустых и скрытых частей, обратных слешей и служебных символов.
    public static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return path.utf8.count <= 255
            && !path.unicodeScalars.contains { $0 == "\\" || $0 == ":" || CharacterSet.controlCharacters.contains($0) }
            && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    /// Несколько эффектов по порядку — один составной; файлы каждого — в своей папке.
    public static func group(_ packages: [EffectPackage], name: String) -> EffectPackage {
        var effects: [CustomEffect] = [], files: [String: Data] = [:]
        for (index, package) in packages.enumerated() {
            let folder = String(index + 1)
            effects.append(package.effect.movingFiles(to: folder))
            for path in package.effect.filePaths {
                files["\(folder)/\(path)"] = package.files[path]
            }
        }
        return EffectPackage(effect: CustomEffect(name: name, content: .group(effects)), files: files)
    }
}
