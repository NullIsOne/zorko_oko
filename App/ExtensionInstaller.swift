import Foundation
import Observation
import SystemExtensions
import ZorkoShared

/// Установка и обновление системного расширения «Zorko Camera».
/// Запрос активации безопасно слать при каждом запуске: если расширение уже стоит, система сразу
/// отвечает «готово», если нужно одобрение — пользователь видит запрос в Системных настройках.
@MainActor @Observable
final class ExtensionInstaller: NSObject {
    enum State: Equatable {
        case unknown
        /// Системные расширения ставятся только из /Applications.
        case notInApplications
        case requesting
        case needsApproval
        case activated
        case needsReboot
        case failed(String)
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")

    private(set) var state: State = .unknown

    var isInApplications: Bool {
        Bundle.main.bundleURL.path.hasPrefix("/Applications/")
    }

    func activate() {
        guard isInApplications else {
            state = .notInApplications
            return
        }
        state = .requesting
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: ZorkoIdentity.extensionBundleID, queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func deactivate() {
        let request = OSSystemExtensionRequest.deactivationRequest(
            forExtensionWithIdentifier: ZorkoIdentity.extensionBundleID, queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }
}

// MARK: - OSSystemExtensionRequestDelegate

extension ExtensionInstaller: OSSystemExtensionRequestDelegate {
    nonisolated func request(_: OSSystemExtensionRequest,
                             actionForReplacingExtension _: OSSystemExtensionProperties,
                             withExtension _: OSSystemExtensionProperties)
        -> OSSystemExtensionRequest.ReplacementAction
    {
        .replace
    }

    nonisolated func requestNeedsUserApproval(_: OSSystemExtensionRequest) {
        Task { @MainActor in self.state = .needsApproval }
    }

    nonisolated func request(_: OSSystemExtensionRequest,
                             didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            self.state = result == .willCompleteAfterReboot ? .needsReboot : .activated
        }
    }

    nonisolated func request(_: OSSystemExtensionRequest, didFailWithError error: Error) {
        let message = (error as NSError).localizedDescription
        let code = (error as NSError).code
        Task { @MainActor in self.state = .failed("\(message) (код \(code))") }
    }
}
