import CoreGraphics
import Foundation
import Observation
import os
import ZorkoProcessing

/// Что лежит на ладони: эмодзи или своя картинка (PNG, JPEG, HEIC с прозрачностью). Часть `GestureSettings`.
public struct PalmItemSettings: Codable, Equatable, Sendable {
    public static let defaultEmoji = "🍎"

    public var emoji = Self.defaultEmoji
    /// Своя картинка — копия в Application Support; nil — эмодзи.
    public var imagePath: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case emoji, imagePath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try container.decodeIfPresent(String.self, forKey: .emoji) ?? Self.defaultEmoji
        imagePath = try container.decodeIfPresent(String.self, forKey: .imagePath)
    }
}

/// Предмет на ладони: выбор эмодзи или своей картинки, копия картинки в Application Support и сброс —
/// как своя заглушка в 0.4. Картинка читается один раз при выборе и при запуске.
@MainActor @Observable
public final class PalmItemController {
    public enum ImportError: LocalizedError, Equatable {
        case unsupported
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .unsupported: "Подходят картинки PNG, JPEG и HEIC"
            case .unreadable: "Картинка не читается"
            }
        }
    }

    /// Своя картинка, если выбрана и читается.
    public private(set) var image: StickerImage?
    /// Своя картинка не прочиталась (файл пропал) — показываем эмодзи.
    public private(set) var failure: String?

    @ObservationIgnored private let gestures: GestureController
    @ObservationIgnored private let directory: URL

    /// `directory` — куда копируются свои картинки (Application Support).
    public init(gestures: GestureController, directory: URL = PalmItemController.defaultDirectory) {
        self.gestures = gestures
        self.directory = directory
        loadImage()
    }

    public nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Zorko Oko/Palm", isDirectory: true)
    }

    public var settings: PalmItemSettings { gestures.settings.palmItem }

    /// Что держится над ладонью.
    public var sticker: Sticker {
        image.map(Sticker.image) ?? .emoji(settings.emoji)
    }

    /// Эмодзи: берётся первый символ; пустое — по умолчанию. Своя картинка при этом не сбрасывается.
    public func setEmoji(_ text: String) {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init)
        gestures.settings.palmItem.emoji = first ?? PalmItemSettings.defaultEmoji
    }

    /// Своя картинка: проверка, копия в Application Support, прежняя своя копия удаляется.
    public func importImage(from url: URL) throws {
        guard StickerImage.fileExtensions.contains(url.pathExtension.lowercased()) else {
            throw ImportError.unsupported
        }
        guard StickerImage.load(url) != nil else {
            throw ImportError.unreadable
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("palm-\(UUID().uuidString).\(url.pathExtension.lowercased())")
        try fileManager.copyItem(at: url, to: destination)
        let previous = settings.imagePath
        gestures.settings.palmItem.imagePath = destination.path
        removeOwnCopy(previous)
        loadImage()
        Self.log.notice("palm item: own \(destination.pathExtension, privacy: .public)")
    }

    /// Снова эмодзи; своя копия удаляется.
    public func resetImage() {
        let previous = settings.imagePath
        gestures.settings.palmItem.imagePath = nil
        removeOwnCopy(previous)
        loadImage()
    }
}

// MARK: - Private

private extension PalmItemController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")

    func loadImage() {
        guard let path = settings.imagePath else {
            image = nil
            failure = nil
            return
        }
        image = StickerImage.load(URL(fileURLWithPath: path))
        failure = image == nil ? ImportError.unreadable.localizedDescription : nil
    }

    func removeOwnCopy(_ path: String?) {
        guard let path, path.hasPrefix(directory.path) else {
            return
        }
        try? FileManager.default.removeItem(atPath: path)
    }
}
