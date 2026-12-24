import ImageIO
import SwiftUI
import ZorkoApp
import ZorkoCore
import ZorkoInput
import ZvonkoKit

/// Панель в строке меню: источник, режимы Kinect, выходное разрешение, превью, статус, микрофон и его уровень.
struct PanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PreviewView(image: model.preview)
                .overlay { previewOverlay }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onAppear { model.previewVisibilityChanged(true) }
                .onDisappear { model.previewVisibilityChanged(false) }
            statusSection
            PresenceRow(presence: model.container.presence)
            GesturesRow(viewModel: model.gestures)
            SubtitlesRow(viewModel: model.subtitles)
            Divider()
            sourcePicker
            sourceSettings
            resolutionRow
            Divider()
            MicrophoneSection(viewModel: model.audio)
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            model.refreshCameras()
            model.permissions.refresh()
            model.audio.refresh()
        }
    }
}

// MARK: - Private

private extension PanelView {
    @ViewBuilder
    var previewOverlay: some View {
        #if DEBUG
        PresenceDebugOverlay(presence: model.container.presence, inputSize: model.inputSize,
                             mirrored: model.container.output.mirrorsPreview)
        #endif
    }

    var statusSection: some View {
        Group {
            StatusRow(title: "Источник", text: model.sourceStatusText, ok: model.sourceState == .running)
            StatusRow(title: model.cameraName,
                      text: model.cameraConnected ? model.outputStatusText : cameraHint,
                      ok: model.cameraConnected)
        }
    }

    var sourcePicker: some View {
        @Bindable var model = model
        return Picker("Источник", selection: $model.selection) {
            Text("Kinect").tag(SourceSelection.kinect)
            ForEach(model.cameras) { camera in
                Text(camera.name).tag(SourceSelection.camera(id: camera.id))
            }
            if model.selectedCameraMissing, case .camera(let id) = model.selection {
                Text("Отключённая камера").tag(SourceSelection.camera(id: id))
            }
        }
    }

    @ViewBuilder
    var resolutionRow: some View {
        @Bindable var model = model
        if model.outputFormats.count > 1 {
            Picker("Разрешение", selection: $model.outputFormat) {
                ForEach(model.outputFormats, id: \.self) { Text($0.title).tag($0) }
            }
        } else {
            LabeledContent("Разрешение", value: model.outputFormat.title)
        }
    }

    /// Высота места под настройки источника: одна и та же для Kinect и вебки, чтобы панель не прыгала
    /// при переключении (по самому высокому варианту — Kinect с кнопкой «Повторить»).
    static let sourceSettingsHeight: CGFloat = 120

    var sourceSettings: some View {
        Group {
            if model.selection == .kinect {
                KinectSettings()
            } else {
                CameraSettings()
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.sourceSettingsHeight, maxHeight: Self.sourceSettingsHeight,
               alignment: .topLeading)
    }

    var footer: some View {
        HStack {
            Button("Эффекты…") {
                openWindow(id: EffectsView.windowID)
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Разрешения…") {
                openWindow(id: OnboardingView.windowID)
                NSApp.activate(ignoringOtherApps: true)
            }
            Spacer()
            Button("Выйти") { NSApp.terminate(nil) }
        }
    }

    var cameraHint: String {
        guard AppModel.usesOwnExtension else {
            return "Камера OBS не найдена"
        }
        return switch model.installer.state {
        case .activated: "Расширение установлено, ждём камеру"
        case .needsApproval: "Разрешите расширение в Системных настройках"
        case .notInApplications: "Переместите Zorko Oko в «Программы»"
        case .failed: "Расширение не установлено"
        default: "Подключение…"
        }
    }
}

/// Настройки вебки: устройство, что реально приходит, и подсказка про разрешение.
private struct CameraSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Камера", value: model.selectedCameraName)
            LabeledContent("Вход", value: model.inputDescription)
            if model.cameraPermissionBlocksSource {
                HStack {
                    Text("Вебкам нужно разрешение «Камера»").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Открыть настройки") { NSWorkspace.shared.open(PermissionsService.cameraSettingsURL) }
                }
            }
        }
        .lineLimit(1)
    }
}

/// Микрофон отдельно от камеры: выбор, уровень и окно «Звук».
private struct MicrophoneSection: View {
    @Bindable var viewModel: AudioViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StatusRow(title: "Микрофон", text: statusText, ok: viewModel.isRunning)
            StatusRow(title: viewModel.callDeviceName, text: viewModel.outputStatusText,
                      ok: viewModel.isSending && !viewModel.isMuted)
            Picker("Слушать", selection: $viewModel.selection) {
                ForEach(viewModel.options) { option in
                    Text(option.title).tag(option.selection)
                        .disabled(!option.isEnabled)
                }
            }
            HStack(spacing: 10) {
                AudioLevelMeterView(value: viewModel.meterValue,
                                    peak: viewModel.isRunning ? viewModel.level.peakMeterValue : 0,
                                    speaking: viewModel.isSpeaking)
                MuteButton(viewModel: viewModel)
                Button("Звук…") {
                    openWindow(id: AudioView.windowID)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            if let note = viewModel.substitutionNote {
                Text(note).font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            if viewModel.permissionBlocksSource {
                HStack {
                    Text(AudioViewModel.deniedHint).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Открыть настройки") { viewModel.openPermissionSettings() }
                }
            }
        }
        .lineLimit(1)
    }

    /// Пока звук идёт — какое устройство слушаем, иначе состояние.
    var statusText: String {
        viewModel.isRunning ? viewModel.sourceName : viewModel.statusText
    }
}

/// Мьют «Zvonko Microphone» иконкой: микрофон, пока звук идёт, перечёркнутый красный — в мьюте. Текст —
/// в подсказке и для VoiceOver.
struct MuteButton: View {
    let viewModel: AudioViewModel

    var body: some View {
        Button { viewModel.toggleMute() } label: {
            Image(systemName: viewModel.muteSymbol)
                .foregroundStyle(viewModel.isMuted ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .frame(width: 16)
        }
        .accessibilityLabel(viewModel.muteActionTitle)
        .help(viewModel.muteActionTitle)
    }
}

private struct KinectSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            Picker("Режим", selection: $model.kinectMode) {
                ForEach(VideoMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack {
                Text("Наклон")
                Slider(value: $model.tilt, in: model.tiltRange, step: 1) { editing in
                    if !editing {
                        model.applyTilt()
                    }
                }
                Text("\(Int(model.tilt))°").monospacedDigit().frame(width: 36, alignment: .trailing)
            }
            .disabled(!model.motorAvailable)

            Toggle("Индикатор записи на светодиоде", isOn: $model.recordingIndicator)
                .help("Мигает красным, пока камеру читает звонок; в покое — зелёный")
                .disabled(!model.motorAvailable)

            if !model.motorAvailable, model.sourceState == .running {
                HStack {
                    Text("Мотор не захватился").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Повторить") { model.retryMotor() }
                }
            }
        }
    }
}

struct StatusRow: View {
    let title: String
    let text: String
    let ok: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Circle().fill(ok ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(title).fontWeight(.medium)
            Spacer()
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(text)
        }
        .font(.callout)
    }
}

#if DEBUG
/// Отладка вёрстки без доступа к строке меню: `ZORKO_PANEL_SNAPSHOT=/tmp/panel.png` — через 8 с после запуска
/// панель с живой моделью рисуется в PNG. ImageRenderer берёт идеальный размер вида, как и окно MenuBarExtra.
@MainActor
enum PanelSnapshot {
    static func scheduleIfRequested(model: AppModel) {
        guard let path = ProcessInfo.processInfo.environment["ZORKO_PANEL_SNAPSHOT"] else {
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            let renderer = ImageRenderer(content: PanelView().environment(model).fixedSize())
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                    "public.png" as CFString, 1, nil)
            else {
                return
            }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }
}
#endif
