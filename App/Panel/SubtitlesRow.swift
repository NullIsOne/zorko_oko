import SwiftUI
import ZorkoApp

/// Строка «Субтитры: вкл / выкл» в панели; подробные настройки — в окне «Эффекты».
struct SubtitlesRow: View {
    @Bindable var viewModel: SubtitlesViewModel

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("Субтитры").fontWeight(.medium)
            Spacer()
            Text(viewModel.statusText)
                .foregroundStyle(.secondary)
                .help(viewModel.problem ?? viewModel.downloadText ?? "")
            Toggle("Субтитры", isOn: $viewModel.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .font(.callout)
    }
}

// MARK: - Private

private extension SubtitlesRow {
    var color: Color {
        if viewModel.problem != nil {
            return .orange
        }
        return viewModel.isRunning ? .green : .secondary
    }
}
