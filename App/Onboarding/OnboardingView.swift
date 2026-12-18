import AVFoundation
import Combine
import SwiftUI
import ZvonkoKit
import ZvonkoOutput

/// Мастер первого запуска: разрешения «Камера» и «Микрофон», одобрение системного расширения.
/// Статус обновляется сам раз в секунду, перезапуск не нужен.
struct OnboardingView: View {
    static let windowID = "onboarding"
    private static let doneKey = "onboarding.done"

    @Environment(AppModel.self) private var model
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    static func shouldShow(_ model: AppModel) -> Bool {
        model.permissions.cameraStatus == .notDetermined
            || model.permissions.microphone.status == .notDetermined
            || (AppModel.usesOwnExtension && !model.installer.isInApplications)
            || UserDefaults.standard.object(forKey: doneKey) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Zorko Oko").font(.largeTitle.bold())
            Text("Чтобы Zoom и Телемост увидели «\(model.cameraName)» и слышали вас, нужны разрешения.")
                .foregroundStyle(.secondary)

            if AppModel.usesOwnExtension, !model.installer.isInApplications {
                notInApplicationsWarning
            }
            outputRow
            cameraRow
            microphoneRow
            systemAudioRow
            virtualMicrophoneRow

            HStack {
                Spacer()
                Button("Готово") {
                    UserDefaults.standard.set(true, forKey: Self.doneKey)
                    NSApp.keyWindow?.close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onReceive(refresh) { _ in model.permissions.refresh() }
    }
}

// MARK: - Private

private extension OnboardingView {
    var notInApplicationsWarning: some View {
        Label("Переместите Zorko Oko в папку «Программы» и откройте оттуда: "
            + "macOS ставит расширения камеры только из /Applications.",
              systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
    }

    /// Куда уходит картинка: своё расширение или камера OBS (мост).
    @ViewBuilder
    var outputRow: some View {
        if AppModel.usesOwnExtension {
            PermissionRow(
                title: "Системное расширение «Zorko Camera»",
                reason: "Сама виртуальная камера. macOS просит одобрить её один раз.",
                status: extensionStatus,
                granted: model.installer.state == .activated,
                actionTitle: model.installer.state == .needsApproval ? "Открыть настройки" : "Установить",
                action: extensionAction
            )
        } else {
            PermissionRow(
                title: "Виртуальная камера OBS",
                reason: "Пока Zorko Oko выводит картинку через камеру OBS: в звонке выберите «OBS Virtual Camera». "
                    + "Нужен установленный OBS Studio и одобренное расширение камеры OBS; сам OBS запускать не нужно.",
                status: model.cameraConnected
                    ? "Найдена, кадры уходят"
                    : "Не найдена: установите OBS и одобрите его расширение камеры",
                granted: model.cameraConnected,
                actionTitle: "Открыть настройки",
                action: { NSWorkspace.shared.open(ExtensionInstaller.settingsURL) }
            )
        }
    }

    var cameraRow: some View {
        PermissionRow(
            title: "Камера",
            reason: "Чтобы брать картинку с обычных вебок, встроенной камеры и iPhone. "
                + "Для Kinect не требуется.",
            status: cameraStatus,
            granted: model.permissions.isCameraGranted,
            actionTitle: model.permissions.cameraStatus == .notDetermined ? "Разрешить" : "Открыть настройки",
            action: { model.permissions.requestCamera() }
        )
    }

    var microphoneRow: some View {
        let microphone = model.permissions.microphone
        return PermissionRow(
            title: "Микрофон",
            reason: "Чтобы брать звук с микрофона Mac, гарнитуры и вебки. Для Kinect не требуется.",
            status: microphone.statusText,
            granted: microphone.isGranted,
            actionTitle: microphone.status == .notDetermined ? "Разрешить" : "Открыть настройки",
            action: { microphone.request() }
        )
    }

    /// «Запись системного звука» — опора эхоподавления (macOS 14.2+). Отдельного запроса у macOS нет:
    /// разрешение спрашивается при первом запуске записи, поэтому «Разрешить» включает эхоподавление.
    var systemAudioRow: some View {
        let audio = model.audio
        return PermissionRow(
            title: "Запись системного звука",
            reason: "Чтобы убрать эхо: Zorko Oko слышит, что играет из динамиков Mac, и вычитает это из микрофона. "
                + "Ничего не записывается и не сохраняется.",
            status: audio.echoStatusText,
            granted: audio.echoCancellation && audio.echoAvailable && !audio.echoNeedsAttention,
            actionTitle: audio.echoCancellation ? "Открыть настройки" : "Разрешить",
            action: {
                if audio.echoCancellation {
                    audio.openEchoSettings()
                } else {
                    audio.echoCancellation = true
                }
            }
        )
    }

    /// Свой виртуальный микрофон «Zvonko Microphone»: его выбирают в звонке.
    var virtualMicrophoneRow: some View {
        let audio = model.audio
        return PermissionRow(
            title: "Виртуальный микрофон «Zvonko Microphone»",
            reason: "Его выбирают в звонке. Ставится в /Library/Audio/Plug-Ins/HAL, нужен пароль администратора.",
            status: audio.plugInStatusText,
            granted: audio.isSending,
            actionTitle: audio.plugInInstallTitle ?? "Обновить состояние",
            action: { audio.plugInInstallTitle == nil ? audio.refresh() : audio.installPlugIn() }
        )
    }

    var extensionStatus: String {
        switch model.installer.state {
        case .unknown: "Не проверено"
        case .notInApplications: "Приложение не в «Программах»"
        case .requesting: "Запрос отправлен…"
        case .needsApproval: "Ждёт одобрения: Системные настройки → Основные → Объекты входа и расширения → Расширения камеры"
        case .activated: "Установлено"
        case .needsReboot: "Нужна перезагрузка Mac"
        case .failed(let message): "Ошибка: \(message)"
        }
    }

    func extensionAction() {
        if model.installer.state == .needsApproval {
            NSWorkspace.shared.open(ExtensionInstaller.settingsURL)
        } else {
            model.installer.activate()
        }
    }

    var cameraStatus: String {
        switch model.permissions.cameraStatus {
        case .authorized: "Разрешено"
        case .denied: "Запрещено. Вебки не будут работать, Kinect работает. Включите в настройках."
        case .restricted: "Ограничено политикой Mac"
        case .notDetermined: "Ещё не спрашивали"
        @unknown default: "Неизвестно"
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let reason: String
    let status: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(granted ? .green : .orange)
                .font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(reason).font(.callout).foregroundStyle(.secondary)
                Text(status).font(.callout)
            }
            Spacer()
            if !granted {
                Button(actionTitle, action: action)
            }
        }
    }
}
