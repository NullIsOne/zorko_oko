import CoreGraphics
import Foundation
import Observation
import os
import ZorkoCore
import ZorkoProcessing

/// Куда отдать заглушку для звонка. В приложении — `FramePipeline`, в тестах — фейк.
public protocol PlaceholderTarget: AnyObject {
    func setPlaceholderMedia(_ media: PlaceholderMedia)
}

extension FramePipeline: PlaceholderTarget {}

/// Заглушки из окна «Эффекты»: техническая (камеры нет: запуск, отключена, источник пропал) и «Скоро вернусь».
public struct PlaceholderSettings: Codable, Equatable, Sendable {
    public var technical = PlaceholderSource.standard
    public var away = PlaceholderSource.standard
    /// Включать «Скоро вернусь» само, когда в кадре никого нет.
    public var autoAway = false
    /// Через сколько секунд без человека, с.
    public var awayDelay: TimeInterval = 10

    public init() {}

    public static let awayDelayRange: ClosedRange<TimeInterval> = 3 ... 120

    enum CodingKeys: String, CodingKey {
        case technical, away, autoAway, awayDelay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PlaceholderSettings()
        technical = (try? container.decodeIfPresent(PlaceholderSource.self, forKey: .technical)) ?? defaults.technical
        away = (try? container.decodeIfPresent(PlaceholderSource.self, forKey: .away)) ?? defaults.away
        autoAway = try container.decodeIfPresent(Bool.self, forKey: .autoAway) ?? defaults.autoAway
        awayDelay = try container.decodeIfPresent(TimeInterval.self, forKey: .awayDelay) ?? defaults.awayDelay
    }
}

/// Своя картинка или видео для заглушек: файл копируется в Application Support (оригинал можно удалить),
/// есть сброс на стандартную. Заглушка «камеры нет» сразу уходит в конвейер; «Скоро вернусь» берёт
/// `media(for: .away)`.
@MainActor @Observable
public final class PlaceholderController {
    public enum Slot: String, CaseIterable, Sendable {
        case technical
        case away
    }

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let target: any PlaceholderTarget
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var cachedMedia: [Slot: PlaceholderMedia] = [:]

    /// Настройки изменились (для «Скоро вернусь»).
    @ObservationIgnored public var onChange: (() -> Void)?

    public var settings: PlaceholderSettings {
        didSet {
            guard settings != oldValue else {
                return
            }
            store.placeholders = settings
            if settings.technical != oldValue.technical {
                cachedMedia[.technical] = nil
            }
            if settings.away != oldValue.away {
                cachedMedia[.away] = nil
            }
            apply()
            onChange?()
        }
    }

    /// Почему вместо своего файла стандартная заглушка (по заглушкам); пусто — всё в порядке.
    public private(set) var failures: [Slot: String] = [:]
    /// Первый кадр каждой заглушки для превью в окне (отдельно от той, что крутит конвейер).
    public private(set) var thumbnails: [Slot: CGImage] = [:]

    /// Превью в пропорциях выхода (16:9, как `hd720`), чтобы не растягивать кадр.
    public static let thumbnailWidth = 192
    public static let thumbnailHeight = 108

    /// Текст стандартных карточек.
    public static func card(for slot: Slot) -> FramePipeline.Placeholder {
        switch slot {
        case .technical: PlaceholderMedia.neutralCard
        case .away: FramePipeline.Placeholder(title: "Скоро вернусь", subtitle: "")
        }
    }

    /// `directory` — куда копируются свои файлы (Application Support).
    public init(store: SettingsStore, target: any PlaceholderTarget,
                directory: URL = PlaceholderController.defaultDirectory) {
        self.store = store
        self.target = target
        self.directory = directory
        self.settings = store.placeholders
        apply()
    }

    public nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Zorko Oko/Placeholders", isDirectory: true)
    }

    /// Заглушка для звонка (создаётся один раз на выбранный файл).
    public func media(for slot: Slot) -> PlaceholderMedia {
        if let media = cachedMedia[slot] {
            return media
        }
        let media = PlaceholderMedia(source: source(for: slot), card: Self.card(for: slot))
        cachedMedia[slot] = media
        failures[slot] = media.failure
        let preview = PlaceholderMedia(source: source(for: slot), card: Self.card(for: slot))
        thumbnails[slot] = preview.frame(format: .hd720, now: 0)
            .flatMap { PreviewImage.make(from: $0, width: Self.thumbnailWidth, height: Self.thumbnailHeight) }
        preview.stop()
        return media
    }

    /// Свой файл для заглушки: проверка (тип, читается, видео до 100 МБ), копия в Application Support,
    /// прежняя своя копия удаляется. Ошибка проверки — заглушка не меняется.
    public func importFile(from url: URL, for slot: Slot) throws {
        _ = try PlaceholderMedia.validate(url)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(slot.rawValue)-\(UUID().uuidString).\(url.pathExtension.lowercased())")
        try fileManager.copyItem(at: url, to: destination)
        guard let copied = PlaceholderMedia.source(forFileAt: destination) else {
            try? fileManager.removeItem(at: destination)
            throw PlaceholderMedia.ValidationError.unsupported
        }
        let previous = source(for: slot)
        setSource(copied, for: slot)
        removeOwnCopy(previous)
        Self.log.notice("placeholder \(slot.rawValue, privacy: .public): own \(destination.pathExtension, privacy: .public)")
    }

    /// Сброс на стандартную карточку; своя копия удаляется.
    public func reset(_ slot: Slot) {
        let previous = source(for: slot)
        setSource(.standard, for: slot)
        removeOwnCopy(previous)
    }
}

// MARK: - Private

private extension PlaceholderController {
    static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "presence")

    func source(for slot: Slot) -> PlaceholderSource {
        switch slot {
        case .technical: settings.technical
        case .away: settings.away
        }
    }

    func setSource(_ source: PlaceholderSource, for slot: Slot) {
        switch slot {
        case .technical: settings.technical = source
        case .away: settings.away = source
        }
    }

    func removeOwnCopy(_ source: PlaceholderSource) {
        guard let path = source.path, path.hasPrefix(directory.path) else {
            return
        }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Заглушка «камеры нет» — в конвейер; ошибки чтения — в `failures`.
    func apply() {
        target.setPlaceholderMedia(media(for: .technical))
        _ = media(for: .away)
        for slot in Slot.allCases {
            failures[slot] = cachedMedia[slot]?.failure
        }
    }
}
