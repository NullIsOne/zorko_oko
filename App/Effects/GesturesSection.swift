import AppKit
import SwiftUI
import ZorkoApp
import ZorkoGestures

/// Раздел «Жесты» окна «Эффекты»: включить жесты, у каждого жеста переключатель и действие, чувствительность
/// (время удержания).
/// В отладочной сборке — «Запись жестов для разбора» и счётчик срабатываний и отказов за сеанс.
struct GesturesSection: View {
    @Bindable var viewModel: GesturesViewModel

    var body: some View {
        Section {
            Toggle("Жесты", isOn: $viewModel.enabled)
            LabeledContent("Удержание") {
                HStack {
                    Slider(value: $viewModel.holdTime, in: viewModel.holdTimeRange, step: 0.05)
                    Text(String(format: "%.2f с", viewModel.holdTime))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
            }
            .disabled(!viewModel.enabled)
            .help("Сколько держать жест в зоне, чтобы он сработал")
            ForEach(viewModel.gesturesInOrder, id: \.self) { gesture in
                bindingRow(gesture)
            }
            .disabled(!viewModel.enabled)
            #if DEBUG
            debugRows
            #endif
        } header: {
            Text("Жесты")
        } footer: {
            Text(viewModel.hint ?? "Жест считается, когда ладонь вынесена вперёд от тела на 20 см и больше")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Private

private extension GesturesSection {
    /// Жест: включён ли и что делает.
    func bindingRow(_ gesture: ZorkoGestures.Gesture) -> some View {
        HStack {
            Toggle(GesturesViewModel.title(of: gesture), isOn: Binding(
                get: { viewModel.binding(for: gesture).enabled },
                set: { viewModel.setEnabled($0, for: gesture) }
            ))
            Spacer()
            // Счёт всегда показывает цифру — выбора действия нет.
            if GestureBindings.choosesAction(gesture) {
                Picker("Действие", selection: Binding(
                    get: { viewModel.binding(for: gesture).action },
                    set: { viewModel.setAction($0, for: gesture) }
                )) {
                    ForEach(GestureAction.allCases, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!viewModel.binding(for: gesture).enabled)
            }
        }
    }

    /// Запись только чисел (позы рук, тело, глубина, решения) в JSON в выбранную папку; видео не пишется.
    @ViewBuilder
    var debugRows: some View {
        HStack {
            Text(viewModel.recordingStatus ?? "Запись жестов для разбора")
                .monospacedDigit()
            Spacer()
            if viewModel.isRecording {
                Button("Стоп") {
                    viewModel.stopRecording()
                    chooseFolder()
                }
            } else {
                Button("Записать") { viewModel.startRecording() }
                    .disabled(!viewModel.canRecord)
                if viewModel.pendingRecording != nil {
                    Button("Сохранить…") { chooseFolder() }
                }
            }
        }
        if let message = viewModel.recordingMessage {
            Text(message)
                .font(.caption)
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
        }
        DisclosureGroup("Счётчик сеанса") {
            if viewModel.tallyLines.isEmpty {
                Text("Пока ничего")
                    .foregroundStyle(.secondary)
            }
            ForEach(viewModel.tallyLines, id: \.self) { line in
                Text(line)
                    .font(.caption.monospacedDigit())
                    .textSelection(.enabled)
            }
            Button("Сбросить") { viewModel.resetTallies() }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Папка для записи жестов (не в репозитории)"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        viewModel.savePendingRecording(to: url)
    }
}
