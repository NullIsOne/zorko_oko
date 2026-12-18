import SwiftUI
import ZvonkoKit

/// «Проверить звук»: запись того, что слышит звонок (после всей обработки и смены голоса), до 5 с с обратным
/// отсчётом, потом сразу проигрывание в колонки или наушники Mac. Запись живёт только в памяти.
struct SoundCheckSection: View {
    let soundCheck: SoundCheck
    @State private var savedText: String?

    var body: some View {
        Section("Проверка звука") {
            HStack {
                Text(statusText)
                    .monospacedDigit()
                    .foregroundStyle(isFailure ? .orange : .primary)
                Spacer()
                if soundCheck.isBusy {
                    Button("Стоп") { soundCheck.stop() }
                } else {
                    Button(soundCheck.state == .idle ? "Проверить звук" : "Ещё раз") { soundCheck.start() }
                }
            }
            Text("Запишем до \(Int(soundCheck.maxDuration)) с того, что уходит в звонок, и сразу проиграем. На диск не сохраняется.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #if DEBUG
            analysisRows
            #endif
        }
    }
}

// MARK: - Private

private extension SoundCheckSection {
    /// Только в отладочной сборке: проверка на 12 с без проигрывания и сохранение для разбора помех —
    /// сырой вход источника, то, что ушло в звонок, и след обработки в /tmp/zorko-audio-debug.
    @ViewBuilder
    var analysisRows: some View {
        HStack {
            Button("Проверка для разбора (\(Int(SoundCheck.analysisDuration)) с)") {
                savedText = nil
                soundCheck.start(forAnalysis: true)
            }
            .disabled(soundCheck.isBusy)
            Spacer()
            Button("Сохранить для разбора") { save() }
                .disabled(!soundCheck.canSaveForAnalysis)
        }
        if let savedText {
            Text(savedText)
                .font(.caption)
                .textSelection(.enabled)
                .foregroundStyle(.secondary)
        }
    }

    func save() {
        do {
            savedText = "Сохранено: \(try soundCheck.saveForAnalysis().path)"
        } catch {
            savedText = "Не сохранилось: \(error.localizedDescription)"
        }
    }

    var statusText: String {
        switch soundCheck.state {
        case .idle:
            "Послушайте себя, как вас слышат"
        case let .recording(remaining):
            "Говорите… \(Int(remaining.rounded(.up))) с"
        case .playing:
            "Проигрываем запись"
        case .finished:
            "Готово"
        case let .failed(message):
            message
        }
    }

    var isFailure: Bool {
        if case .failed = soundCheck.state {
            return true
        }
        return false
    }
}
