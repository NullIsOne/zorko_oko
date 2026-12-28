import SwiftUI
import ZorkoApp
import ZorkoVision

/// Раздел «Осанка» окна «Эффекты»: включить, запомнить ровную позу, чувствительность и частота напоминаний.
struct PostureSection: View {
    @Bindable var viewModel: PostureViewModel

    var body: some View {
        Section {
            Toggle("Напоминать о сутулости", isOn: $viewModel.enabled)
            Group {
                LabeledContent("Сейчас") {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 8, height: 8)
                        Text(viewModel.statusText)
                    }
                }
                Button(viewModel.rememberTitle) { viewModel.remember() }
                    .disabled(viewModel.isCapturing)
                    .help("Сядьте ровно и нажмите; поза запоминается за три секунды")
                Picker("Чувствительность", selection: $viewModel.sensitivity) {
                    ForEach(PostureSensitivity.allCases, id: \.self) { level in
                        Text(PostureViewModel.title(of: level)).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Не чаще раза в", selection: $viewModel.reminderMinutes) {
                    ForEach(PostureSettings.intervals, id: \.self) { minutes in
                        Text("\(minutes) мин").tag(minutes)
                    }
                }
            }
            .disabled(!viewModel.enabled)
            if let hint = viewModel.hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if viewModel.notificationsDenied {
                HStack(alignment: .firstTextBaseline) {
                    Text("Уведомления запрещены — меняется только значок в строке меню")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Настройки…") { viewModel.openNotificationSettings() }
                        .controlSize(.small)
                }
            }
        } header: {
            Text("Осанка")
        } footer: {
            Text("Если голова полминуты ниже и ближе к камере, чем вы запомнили, значок в строке меню станет оранжевым "
                + "и придёт уведомление. Во время звонка уведомлений нет")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { await viewModel.refreshPermission() }
    }
}

// MARK: - Private

private extension PostureSection {
    var color: Color {
        if viewModel.isBad {
            return .orange
        }
        return viewModel.isGood ? .green : .secondary
    }
}
