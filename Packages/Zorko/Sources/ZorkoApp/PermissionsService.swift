import AppKit
import AVFoundation
import Observation

/// Разрешения macOS. Пока одно — «Камера» хост-приложению (нужно только вебкам, Kinect идёт через libusb).
@MainActor @Observable
public final class PermissionsService {
    public static let cameraSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    public private(set) var cameraStatus: AVAuthorizationStatus

    @ObservationIgnored private let readCameraStatus: @MainActor () -> AVAuthorizationStatus

    /// `readCameraStatus` подменяется в тестах.
    public init(readCameraStatus: @escaping @MainActor () -> AVAuthorizationStatus = {
        AVCaptureDevice.authorizationStatus(for: .video)
    }) {
        self.readCameraStatus = readCameraStatus
        self.cameraStatus = readCameraStatus()
    }

    public var isCameraGranted: Bool { cameraStatus == .authorized }

    /// Отказали или запрещено политикой: включить можно только в Системных настройках.
    public var isCameraDenied: Bool { cameraStatus == .denied || cameraStatus == .restricted }

    public func refresh() {
        cameraStatus = readCameraStatus()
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
