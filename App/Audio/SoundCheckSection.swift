import SwiftUI
import ZvonkoKit

/// «Проверить звук»: запись того, что слышит звонок (после всей обработки и смены голоса), до 5 с с обратным
/// отсчётом, потом сразу проигрывание в колонки или наушники Mac. Запись живёт только в памяти.
struct SoundCheckSection: View {
    let soundCheck: SoundCheck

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
        }
    }
}

// MARK: - Private

private extension SoundCheckSection {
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
