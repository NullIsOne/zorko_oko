import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ZorkoCore
import ZorkoGestures
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Бургер и предмет на ладони держатся в кадре, пока держат жест.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct HeldStickerTests {
    let inZone = 0.7

    func setUp(_ fixture: GesturesFixture, reactions: FakeReactions, drawing: FakeDrawing? = nil,
               stickers: @escaping (Gesture) -> Sticker? = GestureActions.defaultSticker) -> GestureActions {
        fixture.gestures.settings.enabled = true
        let actions = GestureActions(reactions: reactions, bindings: { [gestures = fixture.gestures] in gestures.settings.bindings },
                                     drawing: drawing, stickers: stickers)
        fixture.gestures.onStep = { actions.update($0) }
        fixture.gestures.onEvent = { actions.perform($0) }
        return actions
    }

    /// 🍔 появляется, когда бургер сработал, держится размером с расстояние между ладонями и гаснет, когда руки
    /// опустили; одноразовой анимации у него нет.
    @Test func burgerFollowsAndFades() throws {
        let fixture = GesturesFixture()
        let reactions = FakeReactions()
        _ = setUp(fixture, reactions: reactions)
        fixture.feed(SyntheticHands.burger(span: 1.6, depth: inZone), seconds: 1)
        let shown = try #require(reactions.sticker)
        #expect(shown.sticker == .emoji("🍔"))
        #expect(abs(shown.size - 0.24 * 0.9) < 0.03)
        #expect(abs((shown.position?.x ?? 0) - 0.5) < 0.03)
        #expect(reactions.triggered.isEmpty)
        fixture.feed([], seconds: 0.5, start: 1)
        #expect(reactions.sticker == nil)
        #expect(reactions.hides == 1)
    }

    /// Другое действие у бургера — одноразовая анимация вместо 🍔; при вебке 🍔 снизу по центру; пока идёт
    /// рисование, ничего не держится.
    @Test func burgerWithOtherActionsAndModes() {
        let fixture = GesturesFixture()
        let reactions = FakeReactions()
        let actions = setUp(fixture, reactions: reactions)
        fixture.gestures.settings.bindings[.burger].action = .confetti
        fixture.feed(SyntheticHands.burger(depth: inZone), seconds: 1)
        #expect(reactions.sticker == nil)
        #expect(reactions.triggered.map(\.0) == [.confetti])

        let webcam = GesturesFixture()
        let fixed = FakeReactions()
        let webcamActions = setUp(webcam, reactions: fixed)
        webcamActions.usesFixedPosition = true
        webcam.feed(SyntheticHands.burger(depth: inZone), seconds: 1)
        #expect(fixed.sticker != nil)
        #expect(fixed.sticker?.position == nil)

        let drawingFixture = GesturesFixture()
        let quiet = FakeReactions()
        let drawing = FakeDrawing()
        drawing.isDrawing = true
        _ = setUp(drawingFixture, reactions: quiet, drawing: drawing)
        drawingFixture.feed(SyntheticHands.burger(depth: inZone), seconds: 1)
        #expect(quiet.sticker == nil)
        _ = actions
    }

    /// Предмет на ладони — над ладонью, тем, что выбрано в настройках.
    @Test func palmItemAboveHand() throws {
        let fixture = GesturesFixture()
        let reactions = FakeReactions()
        _ = setUp(fixture, reactions: reactions) { $0 == .palmItem ? .emoji("🐱") : nil }
        fixture.feed([SyntheticHands.palmUp(depth: inZone)], seconds: 1)
        let shown = try #require(reactions.sticker)
        #expect(shown.sticker == .emoji("🐱"))
        let palm = SyntheticHands.palmUp(depth: inZone).palmCenter
        #expect(try #require(shown.position?.y) < palm.y - 0.05)
        #expect(abs(shown.size - 0.15 * 1.5) < 0.04)
    }

    /// Предмет на руке: ладонь перевернули — держится; кулак — раздавлен (не просто гаснет); пока идёт рисование,
    /// предмет не появляется.
    @Test func palmItemCrushedByFist() {
        let fixture = GesturesFixture()
        let reactions = FakeReactions()
        _ = setUp(fixture, reactions: reactions) { $0 == .palmItem ? .emoji("🐱") : nil }
        fixture.feed([SyntheticHands.palmUp(depth: inZone)], seconds: 1)
        fixture.feed([SyntheticHands.palm(wrist: CGPoint(x: 0.55, y: 0.75), depth: inZone)], seconds: 0.5, start: 1)
        #expect(reactions.sticker != nil)
        fixture.feed([SyntheticHands.fist(wrist: CGPoint(x: 0.55, y: 0.72), depth: inZone)], seconds: 0.5, start: 1.5)
        #expect(reactions.sticker == nil)
        #expect(reactions.crushes == 1)
        #expect(reactions.hides == 0)

        let drawingFixture = GesturesFixture()
        let drawn = FakeReactions()
        let drawing = FakeDrawing()
        drawing.isDrawing = true
        _ = setUp(drawingFixture, reactions: drawn, drawing: drawing) { $0 == .palmItem ? .emoji("🐱") : nil }
        drawingFixture.gestures.isDrawing = { drawing.isDrawing }
        drawingFixture.feed([SyntheticHands.palmUp(depth: inZone)], seconds: 1)
        #expect(drawn.sticker == nil)
    }

    /// Эмодзи — первый символ; своя картинка копируется в свою папку, прежняя копия удаляется, сброс — снова
    /// эмодзи; не картинка — ошибка, настройки не меняются.
    @Test func palmItemSettings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("palm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = GesturesFixture()
        let controller = PalmItemController(gestures: fixture.gestures, directory: folder.appendingPathComponent("own"))
        #expect(controller.sticker == .emoji(PalmItemSettings.defaultEmoji))
        controller.setEmoji(" 🐱кот")
        #expect(controller.sticker == .emoji("🐱"))
        controller.setEmoji("")
        #expect(fixture.effects.store.gestures.palmItem.emoji == PalmItemSettings.defaultEmoji)

        let source = folder.appendingPathComponent("cat.png")
        try Self.writePNG(to: source)
        try controller.importImage(from: source)
        let first = try #require(fixture.effects.store.gestures.palmItem.imagePath)
        #expect(first.hasPrefix(folder.appendingPathComponent("own").path))
        #expect(controller.image != nil)
        if case .image = controller.sticker {} else {
            Issue.record("ожидалась картинка")
        }
        try controller.importImage(from: source)
        #expect(!FileManager.default.fileExists(atPath: first))
        let text = folder.appendingPathComponent("note.txt")
        try Data("нет".utf8).write(to: text)
        #expect(throws: PalmItemController.ImportError.unsupported) { try controller.importImage(from: text) }
        controller.resetImage()
        #expect(fixture.effects.store.gestures.palmItem.imagePath == nil)
        #expect(controller.sticker == .emoji(PalmItemSettings.defaultEmoji))

        let old = try JSONDecoder().decode(GestureSettings.self, from: Data(#"{"enabled": true}"#.utf8))
        #expect(old.palmItem == PalmItemSettings())
    }

    /// Полупрозрачный красный круг 32×32 в PNG.
    static func writePNG(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.8))
        context.fillEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
