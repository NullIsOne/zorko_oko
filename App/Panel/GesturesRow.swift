import SwiftUI
import ZorkoApp

/// Строка «Жесты: вкл / выкл» в панели; подробные настройки — в окне «Эффекты».
struct GesturesRow: View {
    @Bindable var viewModel: GesturesViewModel

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Circle().fill(viewModel.enabled ? Color.green : Color.secondary).frame(width: 8, height: 8)
            Text("Жесты").fontWeight(.medium)
            Spacer()
            Text(viewModel.enabled ? "вкл" : "выкл")
                .foregroundStyle(.secondary)
            Toggle("Жесты", isOn: $viewModel.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .font(.callout)
    }
}
