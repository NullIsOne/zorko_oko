import AppKit
import Observation
import UserNotifications

/// Разрешение «Уведомления» для осанки. Спрашивается, только когда напоминания включают. После отказа включить
/// можно только в Системных настройках.
@MainActor @Observable
public final class NotificationPermission {
    public enum Status: Sendable, Equatable {
        case notDetermined
        case denied
        case authorized
    }

    public private(set) var status = Status.notDetermined

    @ObservationIgnored private let readStatus: @Sendable () async -> Status
    @ObservationIgnored private let requestAccess: @Sendable () async -> Bool
    @ObservationIgnored private let openSettingsAction: @MainActor () -> Void

    /// Зависимости подменяются в тестах. Система отвечает не сразу, поэтому до первого `refresh` статус —
    /// «не спрашивали».
    public init(readStatus: @escaping @Sendable () async -> Status = { await NotificationPermission.systemStatus() },
                requestAccess: @escaping @Sendable () async -> Bool = { await NotificationPermission.systemRequest() },
                openSettings: @escaping @MainActor () -> Void = { NSWorkspace.shared.open(NotificationPermission.settingsURL) }) {
        self.readStatus = readStatus
        self.requestAccess = requestAccess
        openSettingsAction = openSettings
    }

    public static var settingsURL: URL {
        let id = Bundle.main.bundleIdentifier ?? ""
        return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")
    }

    public var isGranted: Bool { status == .authorized }
    public var isDenied: Bool { status == .denied }

    public func refresh() async {
        let current = await readStatus()
        if current != status {
            status = current
        }
    }

    /// Разрешено ли: в первый раз — системный запрос (ждём ответа), после отказа — false без вопросов.
    @discardableResult
    public func request() async -> Bool {
        await refresh()
        if status == .notDetermined {
            status = await requestAccess() ? .authorized : .denied
        }
        return isGranted
    }

    public func openSettings() {
        openSettingsAction()
    }

    /// Центр уведомлений есть только у приложения: в xctest обращение к нему роняет процесс.
    nonisolated static var hasNotificationCenter: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public nonisolated static func systemStatus() async -> Status {
        guard hasNotificationCenter else {
            return .notDetermined
        }
        return switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        default: .authorized
        }
    }

    public nonisolated static func systemRequest() async -> Bool {
        guard hasNotificationCenter else {
            return false
        }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }
}
