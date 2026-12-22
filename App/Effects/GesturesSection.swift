import SwiftUI
import ZorkoApp

/// Раздел «Жесты» окна «Эффекты»: включить жесты и чувствительность (время удержания).
/// В отладочной сборке — счётчик срабатываний и отказов за сеанс.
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
    @ViewBuilder
    var debugRows: some View {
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
}
