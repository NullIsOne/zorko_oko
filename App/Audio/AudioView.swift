import SwiftUI
import ZvonkoKit

/// Окно «Звук»: источник, уровень и состояние микрофона. Открывается кнопкой в панели по образцу окна «Эффекты»;
/// в следующих шагах сюда добавятся вывод в «Zvonko Microphone», шумоподавление, эхо, луч и смена голоса.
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
                    }
                }
                LabeledContent("Слушаем", value: viewModel.sourceName)
                LabeledContent("Формат", value: viewModel.inputDescription)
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
                Text(viewModel.isSpeaking ? "Говорят" : "Тишина")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { viewModel.refresh() }
    }
}

// MARK: - Private

private extension AudioView {
    var permissionHint: some View {
        HStack {
            Text(AudioViewModel.deniedHint).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Открыть настройки") { viewModel.openPermissionSettings() }
        }
    }
}
