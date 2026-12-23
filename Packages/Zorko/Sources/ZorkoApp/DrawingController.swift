import Foundation
import Observation
import os
import ZorkoGestures
import ZorkoProcessing

/// Рисование в воздухе: шаги распознавателя → перо (`AirPen`) → рисунок в кадре (`AirCanvas`).
/// Включается жестом с действием «Рисовать / Хватит» или кнопкой в панели; работает, только пока включены
/// жесты. Кулак — ластик (стирает, где прошёл); рисунок держится до выключения рисования или действия
/// «Стереть всё».
@MainActor @Observable
public final class DrawingController {
    /// Идёт рисование.
    public private(set) var isOn = false
    /// Перо: где кончик пальца, опущено ли и почему нет — для «Скелета».
    public private(set) var pen = AirPen.State()
    /// Сколько линий в рисунке.
    public private(set) var strokeCount = 0

    /// Рисование включили или выключили (жестом или кнопкой).
    @ObservationIgnored public var onChange: ((Bool) -> Void)?

    @ObservationIgnored private let canvas: AirCanvas
    @ObservationIgnored private var airPen = AirPen()

    public init(canvas: AirCanvas) {
        self.canvas = canvas
    }

    /// Включить или выключить; выключение стирает рисунок.
    public func setOn(_ on: Bool) {
        guard on != isOn else {
            return
        }
        isOn = on
        airPen.reset()
        pen = airPen.state
        canvas.clear()
        canvas.setCursor(nil, down: false)
        canvas.setEraser(nil, radius: 0, aspect: 1)
        strokeCount = 0
        Self.log.notice("drawing \(on ? "on" : "off", privacy: .public)")
        onChange?(on)
    }

    /// Стиль линии из настроек.
    public func apply(_ settings: DrawingSettings) {
        canvas.style = settings.style
        airPen.liftDelay = settings.clampedLiftDelay
    }

    /// Шаг распознавателя (на главном).
    public func process(_ step: GestureStep) {
        guard isOn else {
            return
        }
        let wasErasing = pen.eraser != nil
        for event in airPen.process(step) {
            switch event {
            case .point(let point):
                canvas.add(point)
            case .lift:
                canvas.lift()
            case .erase(let eraser):
                canvas.erase(center: eraser.center, radius: eraser.radius, aspect: eraser.aspect, from: eraser.from)
            }
        }
        pen = airPen.state
        if pen.eraser != nil, !wasErasing {
            Self.log.notice("drawing eraser on")
        }
        canvas.setCursor(pen.eraser == nil ? pen.tip : nil, down: pen.isDown)
        canvas.setEraser(pen.eraser?.center, radius: pen.eraser?.radius ?? 0, aspect: pen.eraser?.aspect ?? 1)
        let strokes = canvas.strokeCount
        if strokes != strokeCount {
            strokeCount = strokes
        }
    }

    /// Стереть весь рисунок, рисование продолжается.
    public func clearAll() {
        canvas.clear()
        strokeCount = 0
        Self.log.notice("drawing cleared")
    }

    /// «рисование · перо опущено · линий 3» — для «Скелета».
    public var status: String? {
        guard isOn else {
            return nil
        }
        let state = pen.eraser != nil ? "ластик" : pen.lift?.label ?? "перо опущено"
        return ["рисование", state, "линий \(strokeCount)"].joined(separator: " · ")
    }
}

extension DrawingController: DrawingToggling {
    public var isDrawing: Bool { isOn }

    public func toggleDrawing() {
        setOn(!isOn)
    }

    public func clearDrawing() {
        clearAll()
    }
}

// MARK: - Private

private extension DrawingController {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "gestures")
}
