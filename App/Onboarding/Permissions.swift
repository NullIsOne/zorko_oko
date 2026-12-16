import AppKit
import AVFoundation
import Observation

/// Разрешение «Камера» хост-приложению (нужно для обычных вебок).
@MainActor @Observable
final class CameraPermission {
    private(set) var status: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)

    var isGranted: Bool { status == .authorized }

    func refresh() {
        status = AVCaptureDevice.authorizationStatus(for: .video)
    }

    func request() {
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { _ in
                Task { @MainActor in self.refresh() }
            }
        } else {
            NSWorkspace.shared.open(Self.settingsURL)
        }
    }

    static let settingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")
}
