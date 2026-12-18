import AppKit
import AVFoundation
import Observation

/// Разрешение «Микрофон»: нужно для микрофонов Mac, гарнитур и вебок. Kinect читается через libusb,
/// ему не нужно (проверяем в шаге 5).
@MainActor @Observable
public final class MicrophonePermission {
    public static let settingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    public private(set) var status: AVAuthorizationStatus

    @ObservationIgnored private let readStatus: @MainActor () -> AVAuthorizationStatus

    /// `readStatus` подменяется в тестах.
    public init(readStatus: @escaping @MainActor () -> AVAuthorizationStatus = {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }) {
        self.readStatus = readStatus
        self.status = readStatus()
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

    /// В первый раз — системный запрос, после отказа — Системные настройки.
    public func request() {
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refresh() }
            }
        } else {
            NSWorkspace.shared.open(Self.settingsURL)
        }
    }

    public var statusText: String {
        switch status {
        case .authorized: "Разрешено"
        case .denied: "Запрещено. Микрофоны Mac не будут работать, Kinect работает. Включите в настройках."
        case .restricted: "Ограничено политикой Mac"
        case .notDetermined: "Ещё не спрашивали"
        @unknown default: "Неизвестно"
        }
    }
}
