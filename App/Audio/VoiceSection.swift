import SwiftUI
import ZvonkoKit
import ZvonkoProcessing

/// Секция «Смена голоса» окна «Звук»: список пресетов и ползунки под ним. Сдвинули ползунок встроенного
/// пресета — «Изменён» и «Сохранить как…»; свои пресеты можно обновить, переименовать и удалить.
struct VoiceSection: View {
    @Bindable var viewModel: AudioViewModel
    @State private var naming: Naming?
    @State private var name = ""
    @State private var showsMore = false

    var body: some View {
        Section {
            Picker("Голос", selection: $viewModel.voiceSelection) {
                Text("Выкл").tag(AudioViewModel.voiceOff)
                ForEach(viewModel.voicePresets) { preset in
                    Text(preset.name).tag(preset.id)
                }
                if viewModel.voiceSelection == AudioViewModel.voiceCustom {
                    Text("Свои настройки").tag(AudioViewModel.voiceCustom)
                }
            }
            if viewModel.voiceEnabled {
                presetActions
                sliders
            }
        } header: {
            Text("Смена голоса")
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Название", text: $name)
            Button("Сохранить") { commitName() }
            Button("Отмена", role: .cancel) { naming = nil }
        }
    }
}

// MARK: - Private

private extension VoiceSection {
    enum Naming {
        case saveAs
        case rename

        var title: String { self == .saveAs ? "Сохранить голос как" : "Переименовать пресет" }
    }

    var presetActions: some View {
        HStack {
            if viewModel.isVoiceModified {
                Text("Изменён").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            if viewModel.canEditSelectedPreset {
                if viewModel.isVoiceModified {
                    Button("Обновить") { viewModel.updateSelectedPreset() }
                }
                Button("Переименовать…") { startNaming(.rename) }
                Button("Удалить", role: .destructive) { viewModel.deleteSelectedPreset() }
            }
            Button("Сохранить как…") { startNaming(.saveAs) }
        }
    }

    /// На виду — высота и тембр; остальное под «Ещё настройки» (полный дизайн — этап 0.9).
    @ViewBuilder
    var sliders: some View {
        slider("Высота", \.pitch, VoiceParameters.pitchRange, step: 1) { AudioViewModel.semitoneText($0) }
        slider("Тембр", \.formant, VoiceParameters.formantRange, step: 1) { AudioViewModel.semitoneText($0) }
        DisclosureGroup("Ещё настройки", isExpanded: $showsMore) {
            slider("Искажение", \.distortion, 0 ... 1) { percent($0) }
            slider("Робот: частота", \.ringFrequency, VoiceParameters.ringFrequencyRange) { "\(Int($0)) Гц" }
            slider("Робот: доля", \.ringMix, 0 ... 1) { percent($0) }
            slider("Эхо: задержка", \.echoDelay, VoiceParameters.echoDelayRange) { "\(Int($0 * 1000)) мс" }
            slider("Эхо: затухание", \.echoFeedback, VoiceParameters.echoFeedbackRange) { percent($0) }
            slider("Эхо: доля", \.echoMix, 0 ... 1) { percent($0) }
            slider("Зал: размер", \.hallSize, 0 ... 1) { percent($0) }
            slider("Зал: доля", \.hallMix, 0 ... 1) { percent($0) }
            slider("Срез низов", \.lowCut, VoiceParameters.lowCutRange) { $0 <= 21 ? "выкл" : "\(Int($0)) Гц" }
            slider("Срез верхов", \.highCut, VoiceParameters.highCutRange) { $0 >= 19_999 ? "выкл" : "\(Int($0)) Гц" }
        }
    }

    func slider(_ title: String, _ keyPath: WritableKeyPath<VoiceParameters, Double>, _ range: ClosedRange<Double>,
                step: Double? = nil, text: @escaping (Double) -> String) -> some View {
        let binding = Binding<Double>(
            get: { viewModel.voice[keyPath: keyPath] },
            set: { viewModel.voice[keyPath: keyPath] = $0 }
        )
        return LabeledContent(title) {
            HStack {
                if let step {
                    Slider(value: binding, in: range, step: step)
                } else {
                    Slider(value: binding, in: range)
                }
                Text(text(binding.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 60, alignment: .trailing)
            }
        }
    }

    func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    func startNaming(_ kind: Naming) {
        name = kind == .rename ? (viewModel.selectedVoicePreset?.name ?? "") : ""
        naming = kind
    }

    func commitName() {
        switch naming {
        case .saveAs: viewModel.saveVoicePreset(named: name)
        case .rename: viewModel.renameSelectedPreset(to: name)
        case nil: break
        }
        naming = nil
    }
}
