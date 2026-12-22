import CoreGraphics
import Foundation
import Observation
import ZorkoGestures

/// Модель раздела «Жесты» окна «Эффекты» и превью «Скелет»: зависимости через `init`, без SwiftUI.
@MainActor @Observable
public final class GesturesViewModel {
    public static let needsKinectHint = "Жесты работают с Kinect"

    /// Превью «Скелет»: руки, тело и зона поверх превью (только в окне, в звонок не идёт).
    public var showsSkeleton = false
    /// Остановленная, но ещё не сохранённая «Запись жестов для разбора».
    public private(set) var pendingRecording: GestureRecording?
    /// Что с записью: сколько записано, куда сохранено или почему не сохранилось.
    public private(set) var recordingMessage: String?

    @ObservationIgnored private let gestures: GestureController
    @ObservationIgnored private let effects: EffectsController
    @ObservationIgnored private let output: OutputController

    public init(gestures: GestureController, effects: EffectsController, output: OutputController) {
        self.gestures = gestures
        self.effects = effects
        self.output = output
    }

    public var enabled: Bool {
        get { gestures.settings.enabled }
        set { gestures.settings.enabled = newValue }
    }

    /// Жесты в 0.5 только с Kinect: по глубине зона надёжнее, чем по точкам вебки.
    public var available: Bool { effects.sourceHasDepth }

    public var hint: String? { available ? nil : Self.needsKinectHint }

    /// Время удержания, с.
    public var holdTime: Double {
        get { gestures.settings.holdTime }
        set { gestures.settings.holdTime = newValue }
    }

    public var holdTimeRange: ClosedRange<Double> { GestureSettings.holdTimeRange }

    /// Последний шаг распознавания для «Скелета»; nil — жесты выключены или рук ещё не искали.
    public var step: GestureStep? { gestures.lastStep }

    /// Размер кадра источника: точки рук — в его долях, а превью показывает кадр, обрезанный до 16:9.
    public var inputSize: CGSize {
        CGSize(width: output.stats.inputWidth, height: output.stats.inputHeight)
    }

    /// Строка состояния «Скелета»: сколько пальцев, какая поза, удержание и почему не сработало.
    public var skeletonStatus: String {
        guard enabled else {
            return "Жесты выключены"
        }
        guard available else {
            return Self.needsKinectHint
        }
        guard let step else {
            return "Ищем руки…"
        }
        return Self.status(step, holdTime: gestures.settings.configuration.holdTime)
    }

    /// Счётчик сеанса (Debug): по строке на жест.
    public var tallyLines: [String] {
        gestures.tallies.values.sorted { $0.label < $1.label }.map(Self.line)
    }

    public func resetTallies() {
        gestures.resetTallies()
    }

    // MARK: - Запись жестов для разбора

    public var isRecording: Bool { gestures.recordedSeconds != nil }

    /// Писать можно, пока жесты включены и источник — Kinect.
    public var canRecord: Bool { enabled && available && !isRecording }

    /// «Запись 1:05» во время записи.
    public var recordingStatus: String? {
        gestures.recordedSeconds.map { seconds in
            String(format: "Запись %d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        }
    }

    public func startRecording() {
        pendingRecording = nil
        recordingMessage = nil
        gestures.startRecording()
    }

    /// Остановить запись; дальше — выбор папки и `savePendingRecording`.
    public func stopRecording() {
        pendingRecording = gestures.stopRecording()
        if let recording = pendingRecording {
            recordingMessage = String(format: "Записано %.0f с, %d кадров — выберите папку", recording.duration,
                                      recording.frames.count)
        }
    }

    public func savePendingRecording(to folder: URL) {
        guard let recording = pendingRecording else {
            return
        }
        do {
            recordingMessage = "Сохранено: \(try GestureController.save(recording, to: folder).path)"
            pendingRecording = nil
        } catch {
            recordingMessage = "Не сохранилось: \(error.localizedDescription)"
        }
    }

    /// «поза ✌️ · пальцев 2 · 0,20/0,30 с · не удержан» — для «Скелета». Поза первой: она и сработает,
    /// а пальцы — подсказка, правильно ли видна каждая рука.
    public nonisolated static func status(_ step: GestureStep, holdTime: Double) -> String {
        var parts: [String] = []
        if let held = step.held {
            parts.append("сработал \(held.label)")
        } else if let pose = step.pose {
            parts.append("поза \(pose.label)")
        }
        parts.append(step.hands.isEmpty ? "рук нет" : "пальцев \(step.fingerCount)")
        if step.held == nil, step.pose != nil, step.candidate != nil {
            parts.append(String(format: "%.2f/%.2f с", step.holdProgress * holdTime, holdTime))
        }
        if let block = step.block {
            parts.append(block.label)
        }
        if let depth = step.body?.depth {
            parts.append(String(format: "тело %.0f см", depth * 100))
        }
        return parts.joined(separator: " · ")
    }

    /// Подпись руки: форма, пальцы, уверенность Vision, глубина ладони и насколько она ближе тела.
    public nonisolated static func label(for hand: HandReading) -> String {
        var parts: [String] = []
        if let shape = hand.shape {
            parts.append("\(title(of: shape.kind)) \(shape.count)")
        } else {
            parts.append("?")
        }
        parts.append(String(format: "%.0f%%", hand.pose.confidence * 100))
        if let depth = hand.pose.depth {
            let ahead = hand.ahead.map { String(format: " (−%.0f)", $0 * 100) } ?? ""
            parts.append(String(format: "%.0f см", depth * 100) + ahead)
        }
        if hand.tooSmall {
            parts.append("мала")
        }
        return parts.joined(separator: " · ")
    }

    public nonisolated static func title(of kind: HandShape.Kind) -> String {
        switch kind {
        case .thumbsUp: "👍"
        case .victory: "✌️"
        case .openPalm: "ладонь"
        case .fist: "кулак"
        case .pointing: "☝️"
        case .other: "—"
        }
    }
}

// MARK: - Private

private extension GesturesViewModel {
    static func line(_ tally: GestureTally) -> String {
        guard tally.rejectedTotal > 0 else {
            return "\(tally.label): сработал \(tally.fired)"
        }
        let reasons = tally.rejected.sorted { $0.value > $1.value }.map { "\($0.key.label) \($0.value)" }
        return "\(tally.label): сработал \(tally.fired), отсечён \(tally.rejectedTotal) (\(reasons.joined(separator: ", ")))"
    }
}
