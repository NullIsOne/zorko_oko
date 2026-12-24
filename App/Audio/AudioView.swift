import SwiftUI
import ZvonkoKit
import ZvonkoOutput
import ZvonkoProcessing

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
                Toggle(isOn: $viewModel.isMuted) {
                    Label("Микрофон выключен", systemImage: viewModel.muteSymbol)
                }
                .accessibilityLabel(viewModel.muteActionTitle)
                .help(viewModel.muteActionTitle + ". Пока микрофон выключен, в звонок идёт тишина, субтитры молчат; "
                    + "после запуска приложения он включён")
                if viewModel.permissionBlocksSource {
                    permissionHint
                }
            }
            Section("Уровень") {
                LabeledContent("До обработки") {
                    meterRow(value: viewModel.meterValue,
                             peak: viewModel.isRunning ? viewModel.level.peakMeterValue : 0,
                             text: viewModel.levelText)
                }
                LabeledContent("В звонок") {
                    meterRow(value: viewModel.outputMeterValue,
                             peak: viewModel.isRunning ? viewModel.outputLevel.peakMeterValue : 0,
                             text: viewModel.outputLevelText)
                }
                Text((viewModel.isSpeaking ? "Говорят" : "Тишина") + " · шкала −60…0 dBFS, RMS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            SoundCheckSection(soundCheck: viewModel.soundCheck)
            beamSection
            cleanupSection
            VoiceSection(viewModel: viewModel)
            outputSection
            plugInSection
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .frame(minHeight: 560, idealHeight: 760)
        .onAppear {
            viewModel.refresh()
            viewModel.windowVisibilityChanged(true)
        }
        .onDisappear { viewModel.windowVisibilityChanged(false) }
    }
}

// MARK: - Private

private extension AudioView {
    func meterRow(value: Double, peak: Double, text: String) -> some View {
        HStack(spacing: 10) {
            AudioLevelMeterView(value: value, peak: peak, speaking: viewModel.isSpeaking)
            Text(text)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }

    /// Луч массива микрофонов Kinect и индикатор направления.
    var beamSection: some View {
        Section("Направленный микрофон (Kinect)") {
            Picker("Луч", selection: $viewModel.beamMode) {
                ForEach(viewModel.beamModes, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                        .disabled(mode == .followMe && !viewModel.followMeAvailable)
                }
            }
            .pickerStyle(.segmented)
            if viewModel.beamMode != .off {
                LabeledContent("Ширина") {
                    Slider(value: $viewModel.beamWidth, in: 0 ... 1)
                }
            }
            DirectionIndicatorView(soundDegrees: viewModel.soundDegrees, soundOpacity: viewModel.soundOpacity,
                                   beamDegrees: viewModel.beamDegrees, beamWidth: viewModel.beamWidth)
            Text(viewModel.directionText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!viewModel.isMicArray)
    }

    /// Эхоподавление, шумоподавление RNNoise, автоусиление с ограничителем, шумовой порог.
    var cleanupSection: some View {
        Section("Чистка звука") {
            if let hint = viewModel.farFieldHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(viewModel.beamMode == .off ? .orange : .secondary)
            }
            Toggle("Эхоподавление", isOn: $viewModel.echoCancellation)
                .disabled(!viewModel.echoAvailable)
                .help("Собеседник не слышит себя из ваших динамиков")
            if viewModel.echoCancellation || !viewModel.echoAvailable {
                HStack {
                    Text(viewModel.echoStatusText)
                        .font(.caption)
                        .foregroundStyle(viewModel.echoNeedsAttention ? .orange : .secondary)
                    Spacer()
                    if viewModel.echoNeedsAttention {
                        Button("Открыть настройки") { viewModel.openEchoSettings() }
                    }
                }
            }
            Toggle("Шумоподавление", isOn: $viewModel.noiseSuppression)
            if viewModel.noiseSuppression {
                LabeledContent("Сила") {
                    Slider(value: $viewModel.suppressionStrength, in: 0 ... 1)
                }
            }
            Toggle("Автоусиление", isOn: $viewModel.autoGain)
                .help("Тихий микрофон (Kinect, далёкая вебка) поднимается до нормы речи, громкий — без перегруза")
            if viewModel.autoGain {
                LabeledContent("Уровень речи") {
                    HStack {
                        Slider(value: $viewModel.targetLevelDB, in: viewModel.targetLevelRange)
                        Text("\(Int(viewModel.targetLevelDB)) dB").monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                }
            }
            Toggle("Шумовой порог", isOn: $viewModel.noiseGate)
                .help("Тише порога — тишина")
            if viewModel.noiseGate {
                LabeledContent("Порог") {
                    HStack {
                        Slider(value: $viewModel.gateThresholdDB, in: viewModel.gateThresholdRange)
                        Text("\(Int(viewModel.gateThresholdDB)) dB").monospacedDigit().frame(width: 56, alignment: .trailing)
                    }
                }
            }
        }
    }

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
            LabeledContent("Состояние") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.outputHasSignal ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                    Text(viewModel.outputStatusText)
                }
            }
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
