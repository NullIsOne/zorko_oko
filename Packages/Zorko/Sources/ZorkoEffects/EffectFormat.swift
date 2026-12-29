import Foundation

/// Файл эффекта в памяти.
public struct EffectFile: Equatable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    /// Расширение строчными буквами.
    public var type: String { (name as NSString).pathExtension.lowercased() }
}

/// Параметр эффекта: ползунок или выбор из списка в окне и число в `effect.json`.
public struct EffectParameter: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let range: ClosedRange<Double>
    public let defaultValue: Double
    /// Варианты списка: значение параметра — номер варианта. Пусто — ползунок.
    public let options: [String]

    public init(id: String, title: String, range: ClosedRange<Double>, defaultValue: Double) {
        self.id = id
        self.title = title
        self.range = range
        self.defaultValue = defaultValue
        options = []
    }

    /// Выбор из списка.
    public init(id: String, title: String, options: [String], defaultOption: Int = 0) {
        self.id = id
        self.title = title
        self.options = options
        range = 0 ... Double(max(options.count - 1, 0))
        defaultValue = Double(defaultOption)
    }

    /// Значение в пределах ползунка (у списка — целый номер варианта); нет или не число — по умолчанию.
    public func value(in values: [String: Double]) -> Double {
        guard let value = values[id], value.isFinite else {
            return defaultValue
        }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return options.isEmpty ? clamped : clamped.rounded()
    }
}

/// Встроенный пример формата: файл делается по запросу и проходит обычный импорт.
public struct EffectSample: Identifiable, Sendable {
    public let id: String
    public let title: String
    /// Id формата, если файл с таким расширением принимают несколько; nil — первый подходящий.
    public let format: String?
    public let makeFile: @Sendable () -> EffectFile

    public init(id: String, title: String, format: String? = nil, makeFile: @escaping @Sendable () -> EffectFile) {
        self.id = id
        self.title = title
        self.format = format
        self.makeFile = makeFile
    }
}

/// Формат эффектов: LUT, картинка, шейдер, аватар… Живёт в своём модуле и подключается через
/// `EffectFormatRegistry` — ядро о конкретных форматах не знает.
public protocol EffectFormat: Sendable {
    /// Постоянный id в `effect.json` («lut.cube»): после выпуска не меняется.
    var id: String { get }
    /// Версия формата: растёт, когда меняется смысл файлов или параметров.
    var version: Int { get }
    var title: String { get }
    /// Расширения файлов, из которых формат делает эффект («Добавить эффект…»).
    var importTypes: [String] { get }
    /// Расширения файлов, допустимых внутри эффекта этого формата.
    var resourceTypes: [String] { get }
    var parameters: [EffectParameter] { get }
    var samples: [EffectSample] { get }
    /// Область нового эффекта: фон-текстуре нужен фон, а не весь кадр.
    var defaultArea: CustomEffect.Area { get }
    /// Есть ли смысл в области. Нет (аватар стоит на лице и шире человека) — эффект всегда на весь кадр, выбора в окне
    /// нет, а сохранённая область не действует.
    var supportsArea: Bool { get }
    /// Рисует аватар, 2D или 3D. Включён может быть только один.
    var isAvatar: Bool { get }

    /// Файл пользователя → файлы эффекта по ролям («lut» → файл). Содержимое потом проверяет `load`.
    func resources(from file: EffectFile) throws -> [String: EffectFile]
    /// Проверить и загрузить файлы по ролям. Дорогая часть: вызывается один раз, не на главном потоке.
    func load(_ resources: [String: Data]) throws -> any EffectContent
    /// Эффект прежней версии формата → нынешняя.
    func upgrade(_ reference: CustomEffect.FormatReference) -> CustomEffect.FormatReference
}

public extension EffectFormat {
    var resourceTypes: [String] { importTypes }
    var parameters: [EffectParameter] { [] }
    var samples: [EffectSample] { [] }
    var defaultArea: CustomEffect.Area { .frame }
    var supportsArea: Bool { true }
    var isAvatar: Bool { false }

    func upgrade(_ reference: CustomEffect.FormatReference) -> CustomEffect.FormatReference {
        var upgraded = reference
        upgraded.version = version
        return upgraded
    }
}

/// Загруженное содержимое эффекта. Смена параметра делает новый шаг, но файлы заново не читает.
public protocol EffectContent: Sendable {
    /// Что нужно от источника. Область по маске добавляет ядро.
    var capabilities: EffectCapabilities { get }
    /// Что сказать пользователю при импорте: например, картинка уменьшена.
    var notices: [String] { get }
    /// Параметры, которые описаны в самом файле (ползунки шейдера), — вдобавок к параметрам формата.
    var parameters: [EffectParameter] { get }
    /// Начальные значения параметров именно для этого файла; остальные — по умолчанию.
    var suggestedParameters: [String: Double] { get }
    /// Рисует вместо человека целую фигуру с телом: всё настоящее вокруг неё, вместе с руками и плечами человека, — фон.
    var replacesPerson: Bool { get }
    /// `parameters` — все параметры формата и файла, уже в пределах ползунков.
    func stage(parameters: [String: Double]) -> any EffectStage
}

public extension EffectContent {
    var capabilities: EffectCapabilities { [] }
    var notices: [String] { [] }
    var parameters: [EffectParameter] { [] }
    var suggestedParameters: [String: Double] { [:] }
    var replacesPerson: Bool { false }
}
