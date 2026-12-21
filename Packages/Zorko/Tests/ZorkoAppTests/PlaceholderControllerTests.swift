import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Конвейер для тестов: запоминает, какая заглушка ему отдана.
final class FakePlaceholderTarget: PlaceholderTarget {
    private(set) var media: [PlaceholderMedia] = []

    func setPlaceholderMedia(_ media: PlaceholderMedia) {
        self.media.append(media)
    }
}

/// Своя заглушка: копия в Application Support, сброс на стандартную, битый файл не меняет выбор.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PlaceholderControllerTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("placeholders-\(UUID().uuidString)")
    let store = SettingsStore(defaults: makeTestDefaults())
    let target = FakePlaceholderTarget()

    func controller() -> PlaceholderController {
        PlaceholderController(store: store, target: target, directory: folder.appendingPathComponent("copies"))
    }

    func picture(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try SyntheticVideo.writePNG(try SyntheticFrames.bars(width: 320, height: 180), to: url)
        return url
    }

    /// По умолчанию — стандартные карточки; в конвейер сразу уходит заглушка «камеры нет».
    @Test func standardByDefault() {
        let controller = controller()
        #expect(controller.settings == PlaceholderSettings())
        #expect(target.media.last?.source == .standard)
        #expect(target.media.last?.card == PlaceholderMedia.neutralCard)
        #expect(controller.media(for: .away).card.title == "Скоро вернусь")
        // Превью в окне — отдельный экземпляр, кадр уже готов для обеих заглушек.
        #expect(controller.thumbnails[.technical]?.width == PlaceholderController.thumbnailWidth)
        #expect(controller.thumbnails[.away] != nil)
    }

    /// Свой файл копируется (оригинал можно удалить), выбор сохраняется; новая копия заменяет прежнюю,
    /// сброс удаляет копию.
    @Test func importCopiesAndResetRemoves() throws {
        let controller = controller()
        let original = try picture("mine.png")
        try controller.importFile(from: original, for: .technical)
        let copy = try #require(controller.settings.technical.path)
        #expect(copy.hasPrefix(folder.appendingPathComponent("copies").path))
        try FileManager.default.removeItem(at: original)
        #expect(FileManager.default.fileExists(atPath: copy))
        #expect(store.placeholders.technical == .image(path: copy))
        #expect(target.media.last?.source == .image(path: copy))
        #expect(controller.failures[.technical] == nil)

        try controller.importFile(from: try picture("second.png"), for: .technical)
        #expect(!FileManager.default.fileExists(atPath: copy))
        let second = try #require(controller.settings.technical.path)
        controller.reset(.technical)
        #expect(controller.settings.technical == .standard)
        #expect(!FileManager.default.fileExists(atPath: second))
        #expect(target.media.last?.source == .standard)
    }

    /// Превью своей квадратной картинки — как в звонке: вписана с полями по бокам, не растянута.
    @Test func thumbnailFitsSquarePicture() throws {
        let controller = controller()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("square.png")
        try SyntheticVideo.writePNG(try SyntheticFrames.make(width: 400, height: 400) { _, _ in (255, 255, 255) }, to: url)
        try controller.importFile(from: url, for: .away)
        _ = controller.media(for: .away)
        let image = try #require(controller.thumbnails[.away])
        #expect(image.width == 192 && image.height == 108)
        var row = [UInt8](repeating: 0, count: 192 * 4)
        let context = try #require(CGContext(
            data: &row, width: 192, height: 1, bitsPerComponent: 8, bytesPerRow: 192 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: -54, width: 192, height: 108))
        let white = (0..<192).filter { row[$0 * 4] > 200 }
        // Квадрат во всю высоту 108: ширина 108 ± сглаживание, по центру.
        #expect(abs(white.count - 108) <= 3, "ширина белого \(white.count)")
        #expect(row[0] < 60 && row[191 * 4] < 60, "по бокам поля")
    }

    /// Битый файл не принимается, прежний выбор остаётся.
    @Test func brokenFileIsRejected() throws {
        let controller = controller()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let broken = folder.appendingPathComponent("broken.mov")
        try Data("не видео".utf8).write(to: broken)
        #expect(throws: PlaceholderMedia.ValidationError.unreadable) {
            try controller.importFile(from: broken, for: .away)
        }
        #expect(controller.settings.away == .standard)
    }

    /// Сохранённый файл пропал — стандартная карточка и сообщение.
    @Test func missingSavedFileShowsCardAndMessage() throws {
        var saved = PlaceholderSettings()
        saved.technical = .video(path: folder.appendingPathComponent("gone.mov").path)
        store.placeholders = saved
        let controller = controller()
        #expect(controller.failures[.technical] != nil)
        #expect(target.media.last?.isAnimated == false)
    }

    /// Старое сохранение без новых полей читается со значениями по умолчанию.
    @Test func decodesPartialSettings() throws {
        let data = Data(#"{"autoAway": true}"#.utf8)
        let settings = try JSONDecoder().decode(PlaceholderSettings.self, from: data)
        #expect(settings.autoAway)
        #expect(settings.awayDelay == 10)
        #expect(settings.technical == .standard)
    }
}
