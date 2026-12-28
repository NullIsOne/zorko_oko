import Foundation
import Observation
import ZorkoVision

/// Модель раздела «Осанка» окна «Эффекты»: зависимости через `init`, без SwiftUI.
@MainActor @Observable
public final class PostureViewModel {
    /// Превью «Осанка (отладка)» поверх превью окна (только в окне, в звонок не идёт).
    public var showsDebug = false
    /// Остановленная, но ещё не сохранённая «Запись позы для разбора».
    public private(set) var pendingRecording: PostureRecording?
    /// Что с записью: сколько записано, куда сохранено или почему не вышло.
    public private(set) var recordingMessage: String?

    @ObservationIgnored private let controller: PostureController

    public init(controller: PostureController) {
        self.controller = controller
    }

    public var enabled: Bool {
        get { controller.settings.enabled }
        set { controller.settings.enabled = newValue }
    }

    public var sensitivity: PostureSensitivity {
        get { controller.settings.sensitivity }
        set { controller.settings.sensitivity = newValue }
    }

    public var reminderMinutes: Int {
        get { controller.settings.reminderMinutes }
        set { controller.settings.reminderMinutes = newValue }
    }

    public nonisolated static func title(of sensitivity: PostureSensitivity) -> String {
        switch sensitivity {
        case .low: "Низкая"
        case .medium: "Средняя"
        case .high: "Высокая"
        }
    }

    /// «ровно / сутулюсь / не видно».
    public var statusText: String {
        guard enabled else {
            return "выкл"
        }
        return switch controller.reading?.state {
        case .good: "ровно"
        case .bad: "сутулюсь"
        case .notVisible, nil: "не видно"
        case .noReference: "нет эталона"
        }
    }

    public var isBad: Bool { controller.isAlerting }
    public var isGood: Bool { controller.reading?.state == .good }

    public var isCapturing: Bool {
        if case .collecting = controller.capture {
            return true
        }
        return false
    }

    public var rememberTitle: String {
        isCapturing ? "Запоминаю, сидите ровно…" : "Запомнить, как сижу ровно"
    }

    public func remember() {
        controller.remember()
    }

    /// Что сделать с эталоном; nil — всё в порядке.
    public var hint: String? {
        guard enabled, !isCapturing else {
            return nil
        }
        if controller.capture == .failed {
            return "Не вышло: лица не видно. Сядьте перед камерой (от Kinect — не ближе полуметра) и попробуйте снова"
        }
        if controller.tiltDroppedReference {
            return "Наклон Kinect поменялся — запомните заново, как сидите ровно"
        }
        if controller.reference == nil {
            return "Сядьте ровно и нажмите «Запомнить»: для каждой камеры — отдельно. Без этого напоминаний нет"
        }
        return nil
    }

    /// Уведомления запрещены: работает только значок.
    public var notificationsDenied: Bool { enabled && controller.permission.isDenied }

    public func openNotificationSettings() {
        controller.permission.openSettings()
    }

    /// Окно открыли: разрешение могли поменять в Системных настройках.
    public func refreshPermission() async {
        await controller.permission.refresh()
    }

    // MARK: - Отладка

    /// Точка графика: доли порога (1 — порог). Сутулость — когда выше порога обе.
    public struct DebugPoint: Equatable, Sendable {
        /// Сколько секунд назад.
        public var age: TimeInterval
        public var drop: Double
        public var closer: Double
    }

    public var debugPoints: [DebugPoint] {
        guard let now = controller.history.last?.time else {
            return []
        }
        return controller.history.compactMap { reading in
            guard let deviation = reading.deviation, let threshold = reading.threshold else {
                return nil
            }
            return DebugPoint(age: now - reading.time, drop: deviation.drop / threshold.drop,
                              closer: deviation.closer / threshold.closer)
        }
    }

    /// «сутулюсь · 34 с из 30 · пропуск: звонок».
    public var debugState: String {
        var parts = [statusText]
        if let reading = controller.reading, reading.slouchingFor > 0 {
            parts.append(String(format: "сутулость %.0f с из %.0f", reading.slouchingFor, PostureEvaluator.badAfter))
        }
        if let skip = controller.lastSkip {
            parts.append("пропуск: \(skip.rawValue)")
        }
        if controller.isInCall {
            parts.append("звонок")
        }
        return parts.joined(separator: " · ")
    }

    /// Текущие числа против эталона.
    public var debugNumbers: String {
        "сейчас \(Self.text(controller.reading?.position)) · эталон \(Self.text(controller.reference?.position))"
    }

    /// «ниже 6,1 (порог 5,0) · ближе 4,0 (порог 3,0) см» — у вебки в процентах высоты лица.
    public var debugDeviation: String {
        guard let reading = controller.reading, let deviation = reading.deviation, let threshold = reading.threshold,
              let position = reading.position else {
            return "отклонения нет"
        }
        let (scale, unit) = switch position {
        case .depth: (1.0, "см")
        case .face: (100.0, "%")
        }
        return String(format: "ниже %.1f (порог %.1f) · ближе %.1f (порог %.1f) %@", deviation.drop * scale,
                      threshold.drop * scale, deviation.closer * scale, threshold.closer * scale, unit)
    }

    public nonisolated static func text(_ position: PosturePosition?) -> String {
        switch position {
        case let .depth(height, distance): String(format: "высота %.1f, до головы %.1f см", height, distance)
        case let .face(center, size): String(format: "центр %.1f%%, лицо %.1f%% кадра", center * 100, size * 100)
        case nil: "—"
        }
    }

    public func remindNow() {
        controller.remindNow()
    }

    public var isRecording: Bool { controller.recordedSeconds != nil }
    public var canRecord: Bool { enabled && controller.reference != nil }
    public var hasPendingRecording: Bool { pendingRecording != nil }

    /// Разметка записи: как человек сидит на самом деле.
    public var recordingLabel: PostureRecording.Label {
        get { controller.recordingLabel }
        set { controller.recordingLabel = newValue }
    }

    public var recordingStatus: String? {
        controller.recordedSeconds.map { seconds in
            String(format: "Запись %d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        }
    }

    public func startRecording() {
        pendingRecording = nil
        recordingMessage = controller.startRecording() ? nil : "Сначала запомните, как сидите ровно"
    }

    /// Остановить запись; дальше — выбор папки и `savePendingRecording`.
    public func stopRecording() {
        pendingRecording = controller.stopRecording()
        if let recording = pendingRecording {
            let report = PostureReplay.text(PostureReplay.run(recording), title: "Записано")
            recordingMessage = report + ". Выберите папку вне репозитория"
        }
    }

    public func savePendingRecording(to folder: URL) {
        guard let recording = pendingRecording else {
            return
        }
        do {
            recordingMessage = "Сохранено: \(try PostureController.save(recording, to: folder).path)"
            pendingRecording = nil
        } catch {
            recordingMessage = "Не сохранилось: \(error.localizedDescription)"
        }
    }
}
