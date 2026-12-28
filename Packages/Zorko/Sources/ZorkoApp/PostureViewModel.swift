import Foundation
import Observation
import ZorkoVision

/// Модель раздела «Осанка» окна «Эффекты»: зависимости через `init`, без SwiftUI.
@MainActor @Observable
public final class PostureViewModel {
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
}
