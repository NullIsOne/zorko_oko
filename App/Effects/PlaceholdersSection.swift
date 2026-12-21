import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZorkoApp
import ZorkoProcessing

/// Раздел «Заглушки» окна «Эффекты»: что видят собеседники, когда камеры нет и когда я отошёл (стандартная
/// карточка, своя картинка или видео по кругу, с превью), и автоматическое «Скоро вернусь» с задержкой.
struct PlaceholdersSection: View {
    @Bindable var placeholders: PlaceholderController
    @State private var importError: String?

    var body: some View {
        Section {
            slotRow(.technical, title: "Когда камеры нет")
            slotRow(.away, title: "Скоро вернусь")
            Toggle("Включать автоматически, когда я отошёл", isOn: $placeholders.settings.autoAway)
            LabeledContent("Через") {
                HStack {
                    Slider(value: $placeholders.settings.awayDelay, in: PlaceholderSettings.awayDelayRange, step: 1)
                    Text("\(Int(placeholders.settings.awayDelay)) с")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
            .disabled(!placeholders.settings.autoAway)
            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Заглушки")
        } footer: {
            Text("Собеседники не видят технических надписей. Видео идёт по кругу без звука, микрофон не выключается.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Private

private extension PlaceholdersSection {
    func slotRow(_ slot: PlaceholderController.Slot, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                thumbnail(slot)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.medium)
                    Text(choiceText(slot))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack {
                        Button("Картинка или видео…") { choose(for: slot) }
                        Button("Стандартная") { placeholders.reset(slot) }
                            .disabled(source(slot) == .standard)
                    }
                    .controlSize(.small)
                }
            }
            if let failure = placeholders.failures[slot] {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Первый кадр заглушки, как его увидят собеседники.
    func thumbnail(_ slot: PlaceholderController.Slot) -> some View {
        let image = placeholders.thumbnails[slot]
        return ZStack {
            Rectangle().fill(.black)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: 96, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    func source(_ slot: PlaceholderController.Slot) -> PlaceholderSource {
        slot == .technical ? placeholders.settings.technical : placeholders.settings.away
    }

    func choiceText(_ slot: PlaceholderController.Slot) -> String {
        switch source(slot) {
        case .standard:
            "Стандартная: «\(PlaceholderController.card(for: slot).title)»"
        case .image:
            "Своя картинка"
        case .video:
            "Своё видео по кругу"
        }
    }

    func choose(for slot: PlaceholderController.Slot) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .quickTimeMovie, .mpeg4Movie]
        panel.allowsMultipleSelection = false
        panel.message = "Картинка (PNG, JPEG, HEIC) или видео (MOV, MP4, до 100 МБ)"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        do {
            try placeholders.importFile(from: url, for: slot)
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}
