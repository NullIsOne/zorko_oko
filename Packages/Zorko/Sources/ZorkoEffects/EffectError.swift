import Foundation

/// Почему эффект не принят или не работает. Тексты показываются в окне как есть.
public enum EffectError: LocalizedError, Equatable {
    /// Файл или эффект целиком больше предела, МБ.
    case tooLarge(limitMegabytes: Int)
    /// Файл не читается.
    case unreadable
    /// Файл с таким расширением не принимает ни один формат.
    case unsupportedFile(String)
    /// `.zorkoeffect` — не zip или испорчен.
    case damagedPackage
    /// В пакете путь наружу: `..`, абсолютный или ссылка.
    case unsafePath(String)
    /// В пакете файл, который формату не нужен.
    case forbiddenFile(String)
    case missingFile(String)
    /// `effect.json` не читается; что именно не так.
    case damagedDescription(String)
    /// `effect.json` новее, чем понимает приложение.
    case newerVersion
    case unknownFormat(String)
    /// Формат известен, но эффект сделан его более новой версией.
    case newerFormat(String)
    /// Слишком много вложенных эффектов.
    case tooComplex
    /// В составном эффекте больше одного аватара.
    case severalAvatars
    /// Эффект не укладывается во время кадра; сколько занял, мс.
    case tooSlow(milliseconds: Double, limit: Double)
    /// Содержимое не прошло проверку формата; причина — от самого формата.
    case invalidContent(String)

    public var errorDescription: String? {
        switch self {
        case .tooLarge(let limit): "Слишком большой файл: можно до \(limit) МБ"
        case .unreadable: "Файл не читается"
        case .unsupportedFile(let type): type.isEmpty ? "Файл без расширения не подходит" : "Файлы «.\(type)» не поддерживаются"
        case .damagedPackage: "Файл эффекта повреждён"
        case .unsafePath(let path): "Небезопасный путь внутри файла эффекта: «\(path)»"
        case .forbiddenFile(let name): "Лишний файл внутри эффекта: «\(name)»"
        case .missingFile(let name): "Внутри эффекта нет файла «\(name)»"
        case .damagedDescription(let reason): "Описание эффекта повреждено: \(reason)"
        case .newerVersion: "Эффект сделан в более новой версии Zorko Oko — обновите приложение"
        case .unknownFormat(let id): "Формат «\(id)» этой версии Zorko Oko неизвестен"
        case .newerFormat(let title): "Формат «\(title)» в этом эффекте новее, чем понимает приложение, — обновите Zorko Oko"
        case .tooComplex: "В эффекте слишком много вложенных эффектов"
        case .severalAvatars: "В наборе несколько аватаров, а на экране может быть только один. Оставьте в наборе один аватар"
        case .tooSlow(let milliseconds, let limit):
            String(format: "Слишком медленный: %.0f мс на кадр, можно до %.0f", milliseconds, limit)
        case .invalidContent(let reason): reason
        }
    }
}
