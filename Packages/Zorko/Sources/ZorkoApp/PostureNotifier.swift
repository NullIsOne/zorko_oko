import Foundation
import os
import UserNotifications

/// Как напоминать о позе. В приложении — уведомление macOS, в тестах — фейк.
@MainActor
public protocol PostureNotifying: AnyObject {
    func remind()
    /// Человек выпрямился: напоминание больше не нужно.
    func withdraw()
}

/// Напоминание «Выпрямитесь» в Центре уведомлений: одно, без звука; новое заменяет прежнее.
@MainActor
public final class PostureNotifier: NSObject, PostureNotifying {
    private static let identifier = "posture"

    override public init() {
        super.init()
    }

    public func remind() {
        guard NotificationPermission.hasNotificationCenter else {
            return
        }
        let center = UNUserNotificationCenter.current()
        // Без делегата macOS не показывает уведомление, пока активно окно самого приложения.
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = "Выпрямитесь"
        content.body = "Голова опустилась и подалась вперёд. Сядьте так, как запомнили."
        center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil)) { error in
            if let error {
                Self.log.error("reminder failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func withdraw() {
        guard NotificationPermission.hasNotificationCenter else {
            return
        }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }
}

extension PostureNotifier: UNUserNotificationCenterDelegate {
    public nonisolated func userNotificationCenter(_: UNUserNotificationCenter,
                                                   willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

// MARK: - Private

private extension PostureNotifier {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "posture")
}
