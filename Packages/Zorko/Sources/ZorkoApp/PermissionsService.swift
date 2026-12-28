import AppKit
import AVFoundation
import Observation
import ZvonkoKit
import ZvonkoSpeech

/// Разрешения macOS: «Камера» (нужна только вебкам, Kinect идёт через libusb), «Микрофон» (микрофоны Mac,
/// гарнитуры, вебки), «Распознавание речи» (субтитры) и «Уведомления» (осанка). «Микрофон» и «Распознавание речи» живут в звуковых
/// модулях, чтобы их взяла и звуковая часть без картинки.
@MainActor @Observable
public final class PermissionsService {
    public static let cameraSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    public private(set) var cameraStatus: AVAuthorizationStatus

    @ObservationIgnored public let microphone: MicrophonePermission
    @ObservationIgnored public let speech: SpeechPermission
    @ObservationIgnored public let notifications: NotificationPermission

    @ObservationIgnored private let readCameraStatus: @MainActor () -> AVAuthorizationStatus

    /// Все зависимости подменяются в тестах.
    public init(readCameraStatus: @escaping @MainActor () -> AVAuthorizationStatus = {
        AVCaptureDevice.authorizationStatus(for: .video)
    }, microphone: MicrophonePermission = MicrophonePermission(), speech: SpeechPermission = SpeechPermission(),
       notifications: NotificationPermission = NotificationPermission()) {
        self.readCameraStatus = readCameraStatus
        self.cameraStatus = readCameraStatus()
        self.microphone = microphone
        self.speech = speech
        self.notifications = notifications
    }

    public var isCameraGranted: Bool { cameraStatus == .authorized }

    /// Отказали или запрещено политикой: включить можно только в Системных настройках.
    public var isCameraDenied: Bool { cameraStatus == .denied || cameraStatus == .restricted }

    public func refresh() {
        let current = readCameraStatus()
        if current != cameraStatus {
            cameraStatus = current
        }
        microphone.refresh()
        speech.refresh()
        Task { await notifications.refresh() }
    }

    /// В первый раз — системный запрос, после отказа — Системные настройки.
    public func requestCamera() {
        if cameraStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { _ in
                Task { @MainActor in self.refresh() }
            }
        } else {
            NSWorkspace.shared.open(Self.cameraSettingsURL)
        }
    }
}
