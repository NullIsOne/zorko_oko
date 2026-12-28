import AppKit
import SwiftUI
import ZorkoApp
import ZorkoVision

/// Раздел «Осанка» окна «Эффекты»: включить, запомнить ровную позу, чувствительность и частота напоминаний.
/// В отладочной сборке — «Напомнить сейчас» и «Запись позы для разбора».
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
            #if DEBUG
            debugRows
            #endif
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

    /// Запись только чисел (положение головы, разметка, решения) в JSON в выбранную папку; видео не пишется.
    @ViewBuilder
    var debugRows: some View {
        HStack {
            Text("Проверить уведомление и значок")
            Spacer()
            Button("Напомнить сейчас") { viewModel.remindNow() }
        }
        HStack {
            Text(viewModel.recordingStatus ?? "Запись позы для разбора")
                .monospacedDigit()
            Spacer()
            if viewModel.isRecording {
                Button("Стоп") { viewModel.stopRecording() }
            } else {
                Button("Записать") { viewModel.startRecording() }
                    .disabled(!viewModel.canRecord)
                if viewModel.hasPendingRecording {
                    Button("Сохранить…") { saveRecording() }
                }
            }
        }
        if viewModel.isRecording {
            HStack {
                Text(viewModel.recordingLabel == .slouching ? "Отмечено: сутулюсь" : "Отмечено: сижу ровно")
                Spacer()
                Button("Ровно ⌘1") { viewModel.recordingLabel = .straight }
                    .keyboardShortcut("1")
                Button("Сутулюсь ⌘2") { viewModel.recordingLabel = .slouching }
                    .keyboardShortcut("2")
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
        panel.message = "Папка для записи позы (вне репозитория)"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        viewModel.savePendingRecording(to: url)
    }
}

#if DEBUG
/// Превью «Осанка (отладка)» (только в окне, не в звонок): положение головы против эталона, отклонение и порог,
/// сколько длится сутулость и график за две минуты.
struct PostureDebugOverlay: View {
    let viewModel: PostureViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(viewModel.debugState)
            Text(viewModel.debugNumbers)
            Text(viewModel.debugDeviation)
            PostureDebugChart(points: viewModel.debugPoints)
                .frame(height: 64)
            HStack(spacing: 10) {
                legend("ниже", PostureDebugChart.dropColor)
                legend("ближе", PostureDebugChart.closerColor)
                Text("пунктир — порог, 2 мин")
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.white)
        .padding(4)
        .background(.black.opacity(0.7))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .allowsHitTesting(false)
    }
}

// MARK: - Private

private extension PostureDebugOverlay {
    func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 12, height: 2)
            Text(title)
        }
    }
}

/// Две линии в долях порога на одной оси: −1…3, порог — 1. Сутулость — когда обе выше пунктира. Где головы
/// не видно, линия рвётся.
private struct PostureDebugChart: View {
    static let dropColor = Color(red: 0.20, green: 0.55, blue: 0.93)
    static let closerColor = Color(red: 0.91, green: 0.40, blue: 0.14)
    static let range = -1.0 ... 3.0
    /// Разрыв в данных длиннее — разрыв линии, с.
    static let gap: TimeInterval = 2

    let points: [PostureViewModel.DebugPoint]

    var body: some View {
        Canvas { context, size in
            var threshold = Path()
            threshold.move(to: CGPoint(x: 0, y: Self.y(1, size)))
            threshold.addLine(to: CGPoint(x: size.width, y: Self.y(1, size)))
            context.stroke(threshold, with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            context.stroke(line(\.drop, size), with: .color(Self.dropColor), lineWidth: 2)
            context.stroke(line(\.closer, size), with: .color(Self.closerColor), lineWidth: 2)
        }
    }
}

private extension PostureDebugChart {
    static func y(_ value: Double, _ size: CGSize) -> CGFloat {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return size.height * (range.upperBound - clamped) / (range.upperBound - range.lowerBound)
    }

    func line(_ value: KeyPath<PostureViewModel.DebugPoint, Double>, _ size: CGSize) -> Path {
        var path = Path()
        var previousAge: TimeInterval?
        for point in points {
            let position = CGPoint(x: size.width * (1 - point.age / PostureController.historyTime),
                                   y: Self.y(point[keyPath: value], size))
            if let previousAge, previousAge - point.age <= Self.gap {
                path.addLine(to: position)
            } else {
                path.move(to: position)
            }
            previousAge = point.age
        }
        return path
    }
}
#endif
