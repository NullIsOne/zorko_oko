import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZorkoApp
import ZorkoProcessing

/// Окно «Эффекты»: превью и настройки фона, глубины и «невидимой стены».
/// Открывается кнопкой в панели; в 0.8 войдёт в главное окно. Вся логика — в `EffectsViewModel`.
struct EffectsView: View {
    static let windowID = "effects"

    @Bindable var viewModel: EffectsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PreviewView(image: viewModel.preview)
                .frame(maxWidth: .infinity)
            Text(viewModel.maskSourceText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Form {
                backgroundSection
                depthSection
            }
            .formStyle(.grouped)
            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

// MARK: - Private

private extension EffectsView {
    var backgroundSection: some View {
        Section("Фон") {
            Picker("Фон", selection: $viewModel.background) {
                ForEach(EffectSettings.Background.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch viewModel.background {
            case .off:
                EmptyView()
            case .blur:
                LabeledContent("Сила") {
                    Slider(value: $viewModel.blurStrength, in: 0 ... 1)
                }
            case .replace:
                replacementPicker
            case .remove:
                ColorPicker("Цвет", selection: removeColorBinding, supportsOpacity: false)
            }
        }
    }

    var replacementPicker: some View {
        HStack {
            Picker("Картинка", selection: $viewModel.replacement) {
                ForEach(viewModel.builtInBackgrounds, id: \.self) { builtIn in
                    Text(builtIn.title).tag(EffectSettings.Replacement.builtIn(builtIn))
                }
                if let custom = viewModel.customBackground {
                    Text("Своя картинка").tag(custom)
                }
            }
            Button("Выбрать…") {
                chooseImage()
            }
        }
    }

    var depthSection: some View {
        Section {
            LabeledContent("Граница") {
                HStack {
                    Slider(value: $viewModel.depthThreshold, in: viewModel.depthThresholdRange, step: 5)
                    Text(String(format: "%.2f м", viewModel.depthThreshold / 100))
                        .monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }
            }
            .disabled(!viewModel.depthAvailable)
            .help(viewModel.depthHint ?? "Всё дальше этой границы — фон")

            Toggle(isOn: $viewModel.invisibleWall) {
                HStack(spacing: 6) {
                    Text("Невидимая стена")
                    if viewModel.wallIsSimplified {
                        Text("без глубины")
                            .font(.caption)
                            .padding(.horizontal, 5)
                            .background(Capsule().fill(Color.yellow.opacity(0.3)))
                    }
                }
            }
        } header: {
            Text("Глубина")
        } footer: {
            VStack(alignment: .leading, spacing: 2) {
                if let hint = viewModel.depthHint {
                    Text(hint)
                }
                Text(viewModel.wallHint)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    var removeColorBinding: Binding<Color> {
        Binding {
            let rgb = viewModel.removeColor
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        } set: { color in
            guard let srgb = NSColor(color).usingColorSpace(.sRGB) else {
                return
            }
            viewModel.removeColor = .init(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent)
        }
    }

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Картинка для фона"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        viewModel.chooseBackground(url)
    }
}
