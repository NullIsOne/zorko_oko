import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZorkoApp
import ZorkoProcessing

/// Окно «Эффекты»: превью и настройки фона, глубины и «невидимой стены», ночного режима и приватности.
/// Открывается кнопкой в панели; в 0.9 войдёт в главное окно. Вся логика — в `EffectsViewModel`.
struct EffectsView: View {
    static let windowID = "effects"

    @Bindable var viewModel: EffectsViewModel
    @Bindable var gestures: GesturesViewModel
    @Bindable var subtitles: SubtitlesViewModel
    @Bindable var posture: PostureViewModel
    @Bindable var customEffects: CustomEffectsViewModel
    let placeholders: PlaceholderController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PreviewView(image: viewModel.preview)
                .overlay {
                    if gestures.showsSkeleton {
                        SkeletonOverlay(viewModel: gestures)
                    }
                    #if DEBUG
                    if subtitles.showsDebug {
                        SubtitleDebugOverlay(viewModel: subtitles)
                    }
                    if customEffects.showsDebug {
                        CustomEffectsDebugOverlay(viewModel: customEffects)
                    }
                    if posture.showsDebug {
                        PostureDebugOverlay(viewModel: posture)
                    }
                    #endif
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity)
                .onAppear { viewModel.previewVisibilityChanged(true) }
                .onDisappear { viewModel.previewVisibilityChanged(false) }
            HStack {
                Text(viewModel.maskSourceText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Зеркальное превью", isOn: $viewModel.mirrorsPreview)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Превью в панели и этом окне как в зеркале: рука вправо от себя идёт вправо. "
                        + "Собеседник видит кадр без отражения")
                Toggle("Скелет", isOn: $gestures.showsSkeleton)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Руки, тело и активная зона поверх превью — только в этом окне, в звонок не идёт")
                #if DEBUG
                Toggle("Субтитры (отладка)", isOn: $subtitles.showsDebug)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Промежуточный и финальный текст, язык с уверенностью, задержка и буквы изо рта — поверх превью")
                #endif
            }
            #if DEBUG
            HStack {
                Toggle("Осанка (отладка)", isOn: $posture.showsDebug)
                    .help("Положение головы против эталона, порог и график за две минуты — поверх превью")
                Toggle("Свои эффекты (отладка)", isOn: $customEffects.showsDebug)
                    .help("Сколько миллисекунд занимает каждый свой эффект и кадр целиком, мимика аватара — поверх превью")
            }
            .toggleStyle(.checkbox)
            .font(.caption)
            #endif
            if viewModel.showsDarkHint {
                darkBanner
            }
            Form {
                backgroundSection
                depthSection
                nightSection
                privacySection
                CustomEffectsSection(viewModel: customEffects)
                SubtitlesSection(viewModel: subtitles)
                GesturesSection(viewModel: gestures)
                PlaceholdersSection(placeholders: placeholders)
                PostureSection(viewModel: posture)
            }
            .formStyle(.grouped)
            .frame(minHeight: 420)
            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 420)
        .effectImportSheet(customEffects)
    }
}

// MARK: - Private

private extension EffectsView {
    var darkBanner: some View {
        HStack {
            Image(systemName: "moon.stars")
            Text("Темно — включить ночной режим?")
            Spacer()
            Button("Включить") {
                viewModel.enableNightMode()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.yellow.opacity(0.2)))
    }

    var backgroundSection: some View {
        Section {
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
                ColorPicker("Цвет", selection: colorBinding(\.removeColor), supportsOpacity: false)
            }
        } header: {
            Text("Фон")
        } footer: {
            if viewModel.backgroundOverridden {
                Text("Голограмма заменяет весь кадр: фон и стена при ней не действуют")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    var nightSection: some View {
        Section {
            Toggle("Ночной режим", isOn: $viewModel.nightMode)
            LabeledContent("Яркость ИК-проектора") {
                HStack {
                    Slider(value: $viewModel.irBrightness, in: EffectsViewModel.irBrightnessRange, step: 1)
                    Text("\(Int(viewModel.irBrightness))")
                        .monospacedDigit()
                        .frame(width: 28, alignment: .trailing)
                }
            }
            .help("Тусклее — меньше точек узора на ночной картинке, но хуже глубина")
            Picker("Окраска", selection: $viewModel.nightTint) {
                ForEach(viewModel.nightTints, id: \.self) { tint in
                    Text(tint.title).tag(tint)
                }
            }
            Toggle("Включать само, когда темно", isOn: $viewModel.nightAutoSwitch)
        } header: {
            Text("Ночь")
        } footer: {
            if let hint = viewModel.nightHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!viewModel.nightAvailable)
    }

    var privacySection: some View {
        Section {
            Picker("Приватность", selection: $viewModel.privacy) {
                ForEach(viewModel.privacyModes, id: \.self) { mode in
                    Text(mode == .hologram && !viewModel.hologramAvailable ? "\(mode.title) (нужна глубина)" : mode.title)
                        .tag(mode)
                }
            }
            switch viewModel.privacy {
            case .silhouette:
                ColorPicker("Цвет силуэта", selection: colorBinding(\.silhouetteColor), supportsOpacity: false)
            case .hologram:
                Picker("Вид", selection: $viewModel.hologramStyle) {
                    ForEach(viewModel.hologramStyles, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!viewModel.hologramAvailable)
            case .off, .stylized:
                EmptyView()
            }
            if viewModel.privacy != .off {
                Toggle("В такт речи", isOn: $viewModel.speechReactive)
                    .help("Силуэт пульсирует, контур стилизации вспыхивает, у голограммы от рта бегут волны, точки разлетаются")
                Toggle("Показывать глаза и рот", isOn: $viewModel.showFaceFeatures)
                    .help("Собеседнику видны глаза и рот, остальное скрыто; рот открывается, когда вы говорите")
            }
        } header: {
            Text("Приватность")
        } footer: {
            if let hint = viewModel.privacyHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    func colorBinding(_ keyPath: ReferenceWritableKeyPath<EffectsViewModel, EffectSettings.RGB>) -> Binding<Color> {
        Binding {
            let rgb = viewModel[keyPath: keyPath]
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        } set: { color in
            guard let srgb = NSColor(color).usingColorSpace(.sRGB) else {
                return
            }
            viewModel[keyPath: keyPath] = .init(red: srgb.redComponent, green: srgb.greenComponent,
                                                blue: srgb.blueComponent)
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
