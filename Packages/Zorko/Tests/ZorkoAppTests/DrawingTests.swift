import CoreGraphics
import Foundation
import Testing
import ZorkoCore
import ZorkoGestures
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Рисование жестом или кнопкой.
@MainActor
final class FakeDrawing: DrawingToggling {
    var isDrawing = false
    var toggles = 0
    var clears = 0

    func toggleDrawing() {
        toggles += 1
        isDrawing.toggle()
    }

    func clearDrawing() {
        clears += 1
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct DrawingTests {
    let inZone = 0.7
    let atBody = 0.95

    func pointing(_ depth: Double, x: Double = 0.5) -> HandPose {
        SyntheticHands.hand(fingers: [true, false, false, false], thumb: .folded, wrist: CGPoint(x: x, y: 0.7), depth: depth)
    }

    /// Указательный в зоне рисует, только пока рисование включено; отвёл руку — новая линия; кулак стирает
    /// только там, где прошёл; «Стереть всё» и выключение стирают весь рисунок.
    @Test func penDrawsLinesAndFistErases() {
        let fixture = GesturesFixture()
        fixture.gestures.settings.enabled = true
        let drawing = DrawingController(canvas: AirCanvas())
        fixture.gestures.onStep = { drawing.process($0) }
        fixture.feed([pointing(inZone)], seconds: 0.5)
        #expect(drawing.strokeCount == 0)
        #expect(drawing.status == nil)

        drawing.setOn(true)
        fixture.feed([pointing(inZone)], seconds: 1, start: 1)
        #expect(drawing.strokeCount == 1)
        #expect(drawing.pen.isDown)
        fixture.feed([pointing(atBody)], seconds: 0.5, start: 2)
        #expect(!drawing.pen.isDown)
        #expect(drawing.status?.contains("перо поднято") == true)
        fixture.feed([pointing(inZone, x: 0.3)], seconds: 0.5, start: 2.5)
        #expect(drawing.strokeCount == 2)
        // Кулак далеко справа от обеих линий — ничего не стирает, только показывает ластик.
        fixture.feed([SyntheticHands.fist(wrist: CGPoint(x: 0.85, y: 0.53), depth: inZone)], seconds: 0.5, start: 3)
        #expect(drawing.strokeCount == 2)
        #expect(drawing.pen.eraser != nil)
        #expect(drawing.status?.contains("ластик") == true)
        // Кулак там, где первая линия (кончик пальца около (0,54; 0,42)): она стёрта, вторая цела.
        fixture.feed([SyntheticHands.fist(wrist: CGPoint(x: 0.54, y: 0.53), depth: inZone)], seconds: 0.5, start: 3.5)
        #expect(drawing.strokeCount == 1)

        fixture.feed([pointing(inZone)], seconds: 0.5, start: 4)
        #expect(drawing.strokeCount == 2)
        drawing.clearAll()
        #expect(drawing.strokeCount == 0)
        #expect(drawing.isOn)
        fixture.feed([pointing(inZone)], seconds: 0.5, start: 5)
        #expect(drawing.strokeCount == 1)
        drawing.setOn(false)
        #expect(drawing.strokeCount == 0)
        #expect(!drawing.pen.isDown)
    }

    /// Жест «Рисовать / Хватит» включает и выключает рисование; пока рисуем, остальные жесты молчат
    /// (указательный при письме — счёт «1»).
    @Test func drawingGestureAndQuietWhileDrawing() {
        let reactions = FakeReactions()
        let targets = FakeGestureTargets()
        let drawing = FakeDrawing()
        var bindings = GestureBindings()
        bindings[.victory].action = .drawing
        bindings[.heart].action = .nextCamera
        bindings[.swipeLeft].action = .clearDrawing
        let actions = GestureActions(reactions: reactions, bindings: { bindings }, sources: targets, drawing: drawing)
        let point = CGPoint(x: 0.5, y: 0.5)
        func event(_ gesture: Gesture, count: Int? = nil) -> GestureEvent {
            GestureEvent(candidate: GestureCandidate(gesture: gesture, count: count, position: point), time: 0)
        }
        actions.perform(event(.victory))
        #expect(drawing.isDrawing)
        actions.perform(event(.count, count: 1))
        actions.perform(event(.heart))
        actions.perform(event(.thumbsUp))
        actions.perform(event(.swipeLeft))
        #expect(drawing.clears == 1)
        #expect(reactions.triggered.isEmpty)
        #expect(targets.switches.isEmpty)
        actions.perform(event(.victory))
        #expect(!drawing.isDrawing)
        actions.perform(event(.count, count: 1))
        #expect(reactions.triggered.map(\.0) == [.number(1)])
        #expect(drawing.toggles == 2)
    }

    /// Настройки рисования прошлых версий читаются с умолчаниями; толщина ограничена; незнакомый цвет — жёлтый.
    /// Прежний ключ «надписи читаются собеседником» (был включён) не читается: рисунок не отражён, перо у пальца.
    @Test func drawingSettings() throws {
        let old = try JSONDecoder().decode(GestureSettings.self, from: Data(#"{"enabled": true}"#.utf8))
        #expect(old.drawing == DrawingSettings())
        #expect(!old.drawing.mirroredForViewer)
        let earlier = try JSONDecoder().decode(DrawingSettings.self, from: Data(#"{"color": "red", "readableForViewer": true}"#.utf8))
        #expect(earlier.color == OverlayColor(red: 0.95, green: 0.25, blue: 0.25))
        #expect(!earlier.mirroredForViewer)
        var mirrored = DrawingSettings()
        mirrored.mirroredForViewer = true
        let again = try JSONDecoder().decode(DrawingSettings.self, from: JSONEncoder().encode(mirrored))
        #expect(again.mirroredForViewer)
        #expect(earlier.liftDelay == AirPen.defaultLiftDelay)
        let slow = try JSONDecoder().decode(DrawingSettings.self, from: Data(#"{"liftDelay": 5}"#.utf8))
        #expect(slow.clampedLiftDelay == DrawingSettings.liftDelayRange.upperBound)
        let odd = try JSONDecoder().decode(DrawingSettings.self, from: Data(#"{"color": "plaid", "width": 1}"#.utf8))
        #expect(odd.color == DrawingSettings.defaultColor)
        #expect(odd.style.width == DrawingSettings.widthRange.upperBound)
        var settings = DrawingSettings()
        settings.color = .white
        #expect(settings.style == AirCanvas.Style(red: 1, green: 1, blue: 1, width: 0.012, mirroredForViewer: false))
    }

    /// Цвет пера до 0.6 хранился именем одного из пяти: читается тем же оттенком, сохраняется уже любым цветом
    /// и читается обратно без потерь.
    @Test func drawingColorMigration() throws {
        let named: [String: OverlayColor] = [
            "yellow": OverlayColor(red: 1, green: 0.85, blue: 0.2),
            "red": OverlayColor(red: 0.95, green: 0.25, blue: 0.25),
            "green": OverlayColor(red: 0.3, green: 0.85, blue: 0.4),
            "blue": OverlayColor(red: 0.3, green: 0.7, blue: 1),
            "white": .white
        ]
        for (name, color) in named {
            let json = Data(#"{"enabled": true, "drawing": {"color": "\#(name)", "width": 0.02}}"#.utf8)
            let gestures = try JSONDecoder().decode(GestureSettings.self, from: json)
            #expect(gestures.drawing.color == color, "\(name)")
            #expect(gestures.drawing.width == 0.02)
        }

        // Через хранилище: старое значение под ключом жестов → новый цвет; любой цвет сохраняется и читается.
        let defaults = makeTestDefaults()
        defaults.set(Data(#"{"enabled": true, "drawing": {"color": "blue"}}"#.utf8), forKey: "gestures.settings")
        let store = SettingsStore(defaults: defaults)
        #expect(store.gestures.drawing.color == named["blue"])
        let custom = OverlayColor(red: 0.6, green: 0.1, blue: 0.9)
        store.gestures.drawing.color = custom
        #expect(SettingsStore(defaults: defaults).gestures.drawing.color == custom)
        #expect(DrawingSettings().color == DrawingSettings.defaultColor)
    }

    /// В окне и панели: рисовать можно, только пока включены жесты; выключили жесты — рисование выключилось.
    @Test func drawingNeedsGestures() {
        let container = AppContainer(settings: SettingsStore(defaults: makeTestDefaults()),
                                     permissions: PermissionsService(readCameraStatus: { .authorized }),
                                     sink: FakeFrameSink(), kinectDevice: FakeKinect(),
                                     makeCamera: { _ in FakeVideoSource() }, listCameras: { [] },
                                     audio: makeTestAudio(), analyzer: nil)
        let viewModel = GesturesViewModel(gestures: container.gestures, effects: container.effects,
                                          output: container.output, drawing: container.drawing)
        #expect(!viewModel.canDraw)
        viewModel.isDrawing = true
        #expect(!viewModel.isDrawing)
        viewModel.enabled = true
        #expect(viewModel.canDraw)
        viewModel.isDrawing = true
        #expect(container.drawing.isOn)
        viewModel.drawingColor = CGColor(srgbRed: 0.3, green: 0.85, blue: 0.4, alpha: 1)
        #expect(container.settings.gestures.drawing.color == OverlayColor(red: 0.3, green: 0.85, blue: 0.4))
        viewModel.enabled = false
        #expect(!container.drawing.isOn)
    }
}
