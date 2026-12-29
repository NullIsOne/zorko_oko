import Foundation
import ZorkoEffects

/// Порядок и включение своих эффектов. В настройках, а не рядом с файлами: у набора `measure` они свои.
public struct CustomEffectSettings: Codable, Equatable, Sendable {
    public var order: [UUID] = []
    public var enabled: Set<UUID> = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        order = try container.decodeIfPresent([UUID].self, forKey: .order) ?? []
        enabled = try container.decodeIfPresent(Set<UUID>.self, forKey: .enabled) ?? []
    }
}

/// Файлы своих эффектов на диске: папка `<id>` с `effect.json` и ресурсами на каждый эффект.
struct EffectStore: Sendable {
    /// Эффект с диска: загруженный или с причиной, почему не работает.
    struct Entry: Sendable {
        var id: UUID
        var effect: CustomEffect?
        var result: Result<LoadedEffect, EffectError>
    }

    let directory: URL
    let registry: EffectFormatRegistry

    /// Все эффекты папки. Дорого (разбор файлов) — не на главном потоке.
    func loadAll() -> [Entry] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { UUID(uuidString: $0.lastPathComponent) }.map(load)
    }

    /// Эффект со всеми файлами — для экспорта и сборки в группу.
    func package(_ effect: CustomEffect) throws -> EffectPackage {
        var files: [String: Data] = [:]
        for path in effect.filePaths {
            files[path] = try file(path, of: effect.id)
        }
        return EffectPackage(effect: effect, files: files)
    }

    /// Новый эффект: сначала ресурсы, последним описание. Не вышло — папки не остаётся.
    func add(_ package: EffectPackage) throws {
        let folder = folder(package.effect.id)
        do {
            for path in package.effect.filePaths {
                guard EffectPackage.isSafe(path), let data = package.files[path] else {
                    throw EffectError.missingFile(path)
                }
                let url = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try saveDescription(package.effect)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func saveDescription(_ effect: CustomEffect) throws {
        let url = folder(effect.id).appendingPathComponent(EffectDescription.fileName)
        try EffectDescription.encode(effect).write(to: url, options: .atomic)
    }

    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: folder(id))
    }
}

// MARK: - Private

private extension EffectStore {
    func folder(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func file(_ path: String, of id: UUID) throws -> Data {
        guard EffectPackage.isSafe(path) else {
            throw EffectError.unsafePath(path)
        }
        guard let data = try? Data(contentsOf: folder(id).appendingPathComponent(path)) else {
            throw EffectError.missingFile(path)
        }
        return data
    }

    func load(_ id: UUID) -> Entry {
        var description: CustomEffect?
        do {
            var effect = try EffectDescription.decode(try file(EffectDescription.fileName, of: id))
            // Имя папки главнее id в файле: папку могли скопировать руками.
            effect.id = id
            description = effect
            return Entry(id: id, effect: effect, result: .success(try registry.load(effect) { try file($0, of: id) }))
        } catch {
            return Entry(id: id, effect: description, result: .failure(error as? EffectError ?? .unreadable))
        }
    }
}
