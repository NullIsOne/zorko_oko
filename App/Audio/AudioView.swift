import SwiftUI
import ZvonkoKit
import ZvonkoOutput

/// Окно «Звук»: источник, уровень, вывод в звонок («Zvonko Microphone») и установка плагина.
/// Открывается кнопкой в панели по образцу окна «Эффекты»; в следующих шагах сюда добавятся шумоподавление,
/// эхо, луч и смена голоса.
/// Вся логика — в `AudioViewModel` (ZvonkoKit), её же возьмёт приложение Zvonko.
struct AudioView: View {
    static let windowID = "audio"

    @Bindable var viewModel: AudioViewModel

    var body: some View {
        Form {
            Section("Источник") {
                Picker("Микрофон", selection: $viewModel.selection) {
                    ForEach(viewModel.options) { option in
                        Text(option.title).tag(option.selection)
                        .disabled(!option.isEnabled)
                    }
                }
                Toggle("Показать виртуальные устройства", isOn: $viewModel.showVirtualDevices)
                    .help("Виртуальные микрофоны других приложений: ZoomAudioDevice, Teams и т. п.")
                LabeledContent("Слушаем", value: viewModel.sourceName)
                if let note = viewModel.substitutionNote {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
                LabeledContent("Формат", value: viewModel.inputDescription)
                if viewModel.hasSystemVolume {
                    systemVolumeRow
                }
                LabeledContent("Состояние", value: viewModel.statusText)
                if viewModel.permissionBlocksSource {
                    permissionHint
                }
            }
            Section("Уровень") {
                HStack(spacing: 10) {
                    AudioLevelMeterView(value: viewModel.meterValue,
                                        peak: viewModel.isRunning ? viewModel.level.peakMeterValue : 0,
                                        speaking: viewModel.isSpeaking)
                    Text(viewModel.levelText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                }
                Text((viewModel.isSpeaking ? "Говорят" : "Тишина") + " · шкала −60…0 dBFS, RMS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            outputSection
            plugInSection
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { viewModel.refresh() }
    }
}

// MARK: - Private

private extension AudioView {
    /// Системная громкость микрофона: составная с «Zvonko Microphone», её меняют и другие приложения.
    var systemVolumeRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Громкость в macOS") {
                HStack {
                    Slider(value: $viewModel.systemVolume, in: 0 ... 1)
                        .disabled(!viewModel.canChangeSystemVolume)
                    Text(viewModel.systemVolumeText)
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }
            if let hint = viewModel.systemVolumeHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    var outputSection: some View {
        Section("Вывод в звонок") {
            LabeledContent("Состояние", value: viewModel.outputStatusText)
            LabeledContent("Вывод", value: viewModel.outputStatsText)
            Text(viewModel.callDeviceHint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    var plugInSection: some View {
        Section("Плагин «Zvonko Microphone»") {
            LabeledContent("Состояние", value: viewModel.plugInStatusText)
            HStack {
                if let title = viewModel.plugInInstallTitle {
                    Button(title) { viewModel.installPlugIn() }
                }
                if viewModel.canUninstallPlugIn {
                    Button("Удалить…") { viewModel.uninstallPlugIn() }
                }
                Spacer()
            }
            .disabled(viewModel.isPlugInBusy)
            Text("Нужен пароль администратора: плагин ставится в /Library/Audio/Plug-Ins/HAL, звук на секунду пропадёт.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    var permissionHint: some View {
        HStack {
            Text(AudioViewModel.deniedHint).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Открыть настройки") { viewModel.openPermissionSettings() }
        }
    }
}
