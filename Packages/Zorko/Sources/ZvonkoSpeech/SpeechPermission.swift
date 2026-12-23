import AppKit
import Observation
import Speech

/// Разрешение «Распознавание речи» для субтитров. Спрашивается, только когда субтитры включают: в первый раз —
/// системный запрос, после отказа — Системные настройки. Распознавание всё равно только на устройстве.
@MainActor @Observable
public final class SpeechPermission {
    public enum Status: Sendable, Equatable {
        case notDetermined
        case denied
        case restricted
        case authorized
    }

    public static let settingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    public private(set) var status: Status

    @ObservationIgnored private let readStatus: @MainActor () -> Status
    @ObservationIgnored private let requestAccess: @MainActor () async -> Status
    @ObservationIgnored private let openSettings: @MainActor () -> Void

    /// Зависимости подменяются в тестах.
    public init(readStatus: @escaping @MainActor () -> Status = { Status(SFSpeechRecognizer.authorizationStatus()) },
                requestAccess: @escaping @MainActor () async -> Status = { await SpeechPermission.systemRequest() },
                openSettings: @escaping @MainActor () -> Void = { NSWorkspace.shared.open(SpeechPermission.settingsURL) }) {
        self.readStatus = readStatus
        self.requestAccess = requestAccess
        self.openSettings = openSettings
        status = readStatus()
    }

    public var isGranted: Bool { status == .authorized }

    /// Отказали или запрещено политикой: включить можно только в Системных настройках.
    public var isDenied: Bool { status == .denied || status == .restricted }

    public func refresh() {
        let current = readStatus()
        if current != status {
            status = current
        }
    }

    /// Разрешено ли: в первый раз — системный запрос (ждём ответа), после отказа — Системные настройки и false.
    public func request() async -> Bool {
        refresh()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            status = await requestAccess()
            return status == .authorized
        case .denied, .restricted:
            openSettings()
            return false
        }
    }

    /// Системный запрос разрешения.
    public nonisolated static func systemRequest() async -> Status {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: Status(status))
            }
        }
    }

    public var statusText: String {
        switch status {
        case .authorized: "Разрешено"
        case .denied: "Запрещено. Субтитры не работают — включите в Системных настройках"
        case .restricted: "Ограничено политикой Mac"
        case .notDetermined: "Ещё не спрашивали"
        }
    }
}

public extension SpeechPermission.Status {
    init(_ status: SFSpeechRecognizerAuthorizationStatus) {
        switch status {
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .notDetermined: self = .notDetermined
        @unknown default: self = .denied
        }
    }
}
