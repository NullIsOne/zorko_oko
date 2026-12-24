import AppKit
import SwiftUI
import ZorkoApp
import ZorkoProcessing

/// Раздел «Субтитры» окна «Эффекты»: включить, язык, шрифт, размер, цвета и положение.
/// В отладочной сборке — «Запись речи для разбора» и счётчик сеанса.
struct SubtitlesSection: View {
    @Bindable var viewModel: SubtitlesViewModel

    var body: some View {
        Section {
            Toggle("Субтитры", isOn: $viewModel.enabled)
            Picker("Язык", selection: $viewModel.language) {
                ForEach(viewModel.languages, id: \.self) { language in
                    Text(language.title).tag(language)
                }
            }
            FontPicker(title: "Шрифт", selection: $viewModel.fontID, fonts: viewModel.fonts)
            Toggle("Жирный", isOn: $viewModel.bold)
            LabeledContent("Размер") {
                Slider(value: $viewModel.size, in: viewModel.sizeRange)
            }
            ColorPicker("Цвет текста", selection: $viewModel.textColor, supportsOpacity: false)
            ColorPicker("Цвет плашки", selection: $viewModel.plateColor, supportsOpacity: false)
            LabeledContent("Плашка") {
                HStack {
                    Slider(value: $viewModel.plateOpacity, in: 0 ... 1)
                    Text(viewModel.plateOpacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .help("Непрозрачность плашки под текстом: 0 — без плашки")
            Picker("Где", selection: $viewModel.position) {
                ForEach(SubtitlePosition.allCases, id: \.self) { position in
                    Text(SubtitlesViewModel.title(of: position)).tag(position)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Буквы изо рта", isOn: $viewModel.lettersFromMouth)
                .help("Новое слово вылетает изо рта по букве и падает на место в строке. Лица в кадре нет — "
                    + "слово сразу в строке")
            #if DEBUG
            debugRows
            #endif
            if let progress = viewModel.downloadProgress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress)
                    if let text = viewModel.downloadText {
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let problem = viewModel.problem {
                HStack(alignment: .firstTextBaseline) {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    if viewModel.problemOpensSettings {
                        Button("Настройки…") { viewModel.openPermissionSettings() }
                            .controlSize(.small)
                    } else {
                        Button("Повторить") { viewModel.retry() }
                            .controlSize(.small)
                    }
                }
            }
        } header: {
            Text("Субтитры")
        } footer: {
            Text("Ваши слова появляются в кадре — их видят все в звонке. Распознавание только на этом Mac, "
                + "звук никуда не уходит")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Private

private extension SubtitlesSection {
    /// Счётчик сеанса, «язык неверный» и «Запись речи для разбора» (обработанный звук и распознавание — в папку
    /// вне репозитория).
    @ViewBuilder
    var debugRows: some View {
        HStack {
            Text(viewModel.statsLine)
                .font(.caption.monospacedDigit())
            Spacer()
            Button("Язык неверный") { viewModel.markWrongLanguage() }
                .controlSize(.small)
                .help("Отметить, что язык последней фразы выбран неверно (счётчик и журнал subtitles)")
            Button("Сбросить") { viewModel.resetStats() }
                .controlSize(.small)
        }
        HStack {
            Text(viewModel.recordingStatus ?? "Запись речи для разбора")
            Spacer()
            if viewModel.isRecording {
                Button("Стоп") { viewModel.stopRecording() }
            } else {
                Button("Записать") { viewModel.startRecording() }
                    .disabled(!viewModel.isRunning)
                if viewModel.hasPendingRecording {
                    Button("Сохранить…") { saveRecording() }
                }
            }
        }
        if let message = viewModel.recordingMessage {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    func saveRecording() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Папка для записи речи (вне репозитория)"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        viewModel.savePendingRecording(to: url)
    }
}

#if DEBUG
/// Превью «Субтитры (отладка)» (только в окне, не в звонок): промежуточный текст серым, финальный белым,
/// язык с уверенностью ru и en, задержка «конец слова → текст» и «Буквы изо рта»: где рот, сколько букв
/// в полёте, сколько слов летело и время рендера (обновляется 4 раза в секунду).
struct SubtitleDebugOverlay: View {
    let viewModel: SubtitlesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(viewModel.debugFinal.isEmpty ? "—" : viewModel.debugFinal)
                .foregroundStyle(.white)
            if !viewModel.debugPartial.isEmpty {
                Text(viewModel.debugPartial)
                    .foregroundStyle(.gray)
            }
            Text(viewModel.debugLanguage)
                .foregroundStyle(.yellow)
            Text(viewModel.debugLatency)
                .foregroundStyle(.yellow)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(viewModel.debugLetters)
                    .foregroundStyle(.cyan)
            }
        }
        .font(.caption2.monospacedDigit())
        .lineLimit(2)
        .padding(4)
        .background(.black.opacity(0.6))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}
#endif

/// Выбор шрифта из установленных; первым — системный.
struct FontPicker: View {
    let title: String
    @Binding var selection: String
    let fonts: [(id: String, title: String)]

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(fonts, id: \.id) { font in
                Text(font.title).tag(font.id)
            }
        }
    }
}
