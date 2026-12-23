import SwiftUI
import ZorkoApp
import ZorkoProcessing

/// Раздел «Субтитры» окна «Эффекты»: включить, язык, шрифт, размер, цвета и положение.
struct SubtitlesSection: View {
    @Bindable var viewModel: SubtitlesViewModel

    var body: some View {
        Section {
            Toggle("Субтитры", isOn: $viewModel.enabled)
            Picker("Язык", selection: $viewModel.language) {
                ForEach(viewModel.languages, id: \.self) { language in
                    Text(language.title).tag(language)
                }
            }
            FontPicker(title: "Шрифт", selection: $viewModel.fontID, fonts: viewModel.fonts)
            Toggle("Жирный", isOn: $viewModel.bold)
            LabeledContent("Размер") {
                Slider(value: $viewModel.size, in: viewModel.sizeRange)
            }
            ColorPicker("Цвет текста", selection: $viewModel.textColor, supportsOpacity: false)
            ColorPicker("Цвет плашки", selection: $viewModel.plateColor, supportsOpacity: false)
            LabeledContent("Плашка") {
                HStack {
                    Slider(value: $viewModel.plateOpacity, in: 0 ... 1)
                    Text(viewModel.plateOpacity, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .help("Непрозрачность плашки под текстом: 0 — без плашки")
            Picker("Где", selection: $viewModel.position) {
                ForEach(SubtitlePosition.allCases, id: \.self) { position in
                    Text(SubtitlesViewModel.title(of: position)).tag(position)
                }
            }
            .pickerStyle(.segmented)
            if let problem = viewModel.problem {
                HStack(alignment: .firstTextBaseline) {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Настройки…") { viewModel.openPermissionSettings() }
                        .controlSize(.small)
                }
            }
        } header: {
            Text("Субтитры")
        } footer: {
            Text("Ваши слова появляются в кадре — их видят все в звонке. Распознавание только на этом Mac, "
                + "звук никуда не уходит")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Выбор шрифта из установленных; первым — системный.
struct FontPicker: View {
    let title: String
    @Binding var selection: String
    let fonts: [(id: String, title: String)]

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(fonts, id: \.id) { font in
                Text(font.title).tag(font.id)
            }
        }
    }
}
