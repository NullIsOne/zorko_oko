import Foundation

/// Реестр форматов. Собирается в `AppContainer`; новый формат — новый тип и одна строка там.
public struct EffectFormatRegistry: Sendable {
    /// Пределы составного эффекта: вложенность и число форматов во всём эффекте.
    static let maximumDepth = 4
    static let maximumFormats = 16

    public private(set) var formats: [any EffectFormat] = []

    /// Одинаковые id недопустимы: остаётся последний зарегистрированный.
    public init(_ formats: [any EffectFormat] = []) {
        formats.forEach { register($0) }
    }

    public mutating func register(_ format: any EffectFormat) {
        formats.removeAll { $0.id == format.id }
        formats.append(format)
    }

    public func format(_ id: String) throws -> any EffectFormat {
        guard let format = formats.first(where: { $0.id == id }) else {
            throw EffectError.unknownFormat(id)
        }
        return format
    }

    /// Расширения файлов, которые можно добавить.
    public var importTypes: [String] {
        formats.flatMap(\.importTypes)
    }

    public var samples: [EffectSample] {
        formats.flatMap(\.samples)
    }

    /// Форматы, которые принимают файл с таким расширением: у картинки их несколько, выбирает пользователь.
    public func formats(importing type: String) -> [any EffectFormat] {
        formats.filter { $0.importTypes.contains(type.lowercased()) }
    }

    /// Расширения файлов, допустимых внутри этого эффекта.
    public func resourceTypes(for effect: CustomEffect) throws -> Set<String> {
        Set(try effect.references.flatMap { try format($0.id).resourceTypes })
    }

    /// Файл пользователя → описание эффекта и его файлы (путь → данные). Расширение могут принимать несколько
    /// форматов: берётся `formatID`, а без него — первый, которому файл подошёл.
    public func importFile(_ file: EffectFile, as formatID: String? = nil) throws -> (effect: CustomEffect, files: [String: Data]) {
        var failure: Error = EffectError.unsupportedFile(file.type)
        for format in formats(importing: file.type) where formatID == nil || format.id == formatID {
            do {
                let resources = try format.resources(from: file)
                let content = try format.load(resources.mapValues(\.data))
                let reference = CustomEffect.FormatReference(id: format.id, version: format.version,
                                                             parameters: content.suggestedParameters,
                                                             files: resources.mapValues(\.name))
                let files = Dictionary(resources.values.map { ($0.name, $0.data) }) { first, _ in first }
                let name = (file.name as NSString).deletingPathExtension
                return (CustomEffect(name: name, area: format.defaultArea, content: .format(reference)), files)
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// Загрузить эффект со вложенными; `file` отдаёт файл эффекта по пути.
    public func load(_ effect: CustomEffect, file: (String) throws -> Data) throws -> LoadedEffect {
        guard effect.references.count <= Self.maximumFormats else {
            throw EffectError.tooComplex
        }
        // О незнакомом формате скажет сама загрузка.
        guard effect.references.filter({ (try? format($0.id))?.isAvatar == true }).count <= 1 else {
            throw EffectError.severalAvatars
        }
        return try load(effect, depth: 1, file: file)
    }
}

// MARK: - Private

private extension EffectFormatRegistry {
    func load(_ effect: CustomEffect, depth: Int, file: (String) throws -> Data) throws -> LoadedEffect {
        guard depth <= Self.maximumDepth else {
            throw EffectError.tooComplex
        }
        switch effect.content {
        case .group(let effects):
            return LoadedEffect(effect, group: try effects.map { try load($0, depth: depth + 1, file: file) })
        case .format(let reference):
            let format = try format(reference.id)
            guard reference.version <= format.version else {
                throw EffectError.newerFormat(format.title)
            }
            var current = effect
            if reference.version < format.version {
                current.content = .format(format.upgrade(reference))
            }
            let content = try format.load(try reference.files.mapValues(file))
            return LoadedEffect(current, format: format, content: content)
        }
    }
}
