import Foundation

/// Свой эффект пользователя: формат с файлами и параметрами или группа других эффектов по порядку.
/// Это описание (`effect.json`), загруженный эффект — `LoadedEffect`.
public struct CustomEffect: Equatable, Identifiable, Sendable {
    /// К чему применяется эффект.
    public enum Area: String, Codable, CaseIterable, Sendable {
        case frame
        case person
        case background

        public var title: String {
            switch self {
            case .frame: "Весь кадр"
            case .person: "Человек"
            case .background: "Фон"
            }
        }
    }

    /// Ссылка на формат из реестра.
    public struct FormatReference: Equatable, Sendable {
        public var id: String
        public var version: Int
        public var parameters: [String: Double]
        /// Роль файла → путь внутри эффекта.
        public var files: [String: String]

        public init(id: String, version: Int, parameters: [String: Double] = [:], files: [String: String] = [:]) {
            self.id = id
            self.version = version
            self.parameters = parameters
            self.files = files
        }
    }

    public enum Content: Equatable, Sendable {
        case format(FormatReference)
        case group([CustomEffect])
    }

    public var id: UUID
    public var name: String
    public var area: Area
    public var content: Content

    public init(id: UUID = UUID(), name: String, area: Area = .frame, content: Content) {
        self.id = id
        self.name = name
        self.area = area
        self.content = content
    }

    /// Форматы эффекта со всеми вложенными, по порядку.
    public var references: [FormatReference] {
        switch content {
        case .format(let reference): [reference]
        case .group(let effects): effects.flatMap(\.references)
        }
    }

    /// Все файлы эффекта, со вложенными.
    public var filePaths: Set<String> {
        Set(references.flatMap(\.files.values))
    }

    /// Тот же эффект, но его файлы лежат в папке `folder` (для сборки нескольких эффектов в один).
    public func movingFiles(to folder: String) -> CustomEffect {
        var moved = self
        switch content {
        case .format(var reference):
            reference.files = reference.files.mapValues { "\(folder)/\($0)" }
            moved.content = .format(reference)
        case .group(let effects):
            moved.content = .group(effects.map { $0.movingFiles(to: folder) })
        }
        return moved
    }
}

extension CustomEffect: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, area, format, formatVersion, parameters, files, effects
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // У вложенных эффектов id необязателен: на них никто не ссылается.
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        area = try container.decodeIfPresent(Area.self, forKey: .area) ?? .frame
        if let effects = try container.decodeIfPresent([CustomEffect].self, forKey: .effects) {
            content = .group(effects)
        } else {
            content = .format(FormatReference(
                id: try container.decode(String.self, forKey: .format),
                version: try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1,
                parameters: try container.decodeIfPresent([String: Double].self, forKey: .parameters) ?? [:],
                files: try container.decodeIfPresent([String: String].self, forKey: .files) ?? [:]
            ))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(area, forKey: .area)
        switch content {
        case .format(let reference):
            try container.encode(reference.id, forKey: .format)
            try container.encode(reference.version, forKey: .formatVersion)
            try container.encode(reference.parameters, forKey: .parameters)
            try container.encode(reference.files, forKey: .files)
        case .group(let effects):
            try container.encode(effects, forKey: .effects)
        }
    }
}
