import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZorkoApp
import ZorkoEffects

/// Раздел «Свои эффекты» окна «Эффекты»: список в порядке применения (перетаскивается), включение, область,
/// ползунки формата, экспорт и «Добавить эффект…» с превью.
struct CustomEffectsSection: View {
    let viewModel: CustomEffectsViewModel

    var body: some View {
        Section {
            ForEach(viewModel.items) { item in
                CustomEffectRow(viewModel: viewModel, item: item)
                    .dropDestination(for: String.self) { ids, _ in
                        ids.first.map { viewModel.move($0, onto: item) } ?? false
                    }
            }
            HStack {
                Menu("Добавить эффект") {
                    Button("Из файла…") { chooseFiles() }
                    Section("Примеры") {
                        ForEach(viewModel.samples) { sample in
                            Button(sample.title) { viewModel.add(sample) }
                        }
                    }
                }
                .fixedSize()
                .disabled(viewModel.isImporting)
                if viewModel.isImporting {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if viewModel.canGroup {
                    Button("Собрать в один") { viewModel.groupEnabled() }
                        .help("Включённые эффекты станут одним эффектом: его можно экспортировать одним файлом")
                }
            }
            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            #if DEBUG
            sampleRow
            #endif
        } header: {
            Text("Свои эффекты")
        } footer: {
            Text("LUT (.cube), картинка (PNG, JPEG, HEIC), набор фильтров (.json), шейдер (.metal), аватар из картинок (.zip) "
                + "или готовый эффект (.zorkoeffect). Применяются сверху вниз поверх фона и приватности; "
                + "порядок меняется перетаскиванием. Аватар включён только один: новый выключает прежний")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Private

private extension CustomEffectsSection {
    /// Кадр, маска и глубина — для офлайн-тестов цепочки (`TEST_RUNNER_ZORKO_EFFECT_FRAMES`).
    @ViewBuilder
    var sampleRow: some View {
        HStack {
            Text("Кадр-образец для разбора")
            Spacer()
            Button("Сохранить…") { saveSample() }
        }
        if let message = viewModel.sampleMessage {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    func saveSample() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Папка для кадра-образца (вне репозитория: в кадре лицо)"
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        Task { await viewModel.saveSample(to: url) }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = viewModel.importTypes.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "LUT (.cube), картинка, набор фильтров (.json), шейдер (.metal), аватар (.zip) или эффект Zorko Oko (.zorkoeffect)"
        guard panel.runModal() == .OK else {
            return
        }
        viewModel.open(panel.urls)
    }
}

extension View {
    /// Превью нового эффекта с «Добавить» и «Отмена» — лист окна «Эффекты». Закрывается только этими кнопками
    /// (Esc — «Отмена»), поэтому запись в привязку не нужна.
    func effectImportSheet(_ viewModel: CustomEffectsViewModel) -> some View {
        sheet(item: Binding { viewModel.pending } set: { _ in }) { pending in
            EffectImportSheet(viewModel: viewModel, pending: pending)
                .interactiveDismissDisabled()
        }
    }
}

/// Строка эффекта: включение, имя, область, ползунки и меню.
private struct CustomEffectRow: View {
    let viewModel: CustomEffectsViewModel
    let item: CustomEffectsViewModel.Item

    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isRemoving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .help("Перетащите, чтобы изменить порядок")
                    // Только за ручку: иначе перетаскивание спорит с ползунками строки.
                    .draggable(item.id.uuidString) {
                        Text(item.effect.name).padding(6)
                    }
                Toggle(isOn: enabledBinding) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.effect.name).lineLimit(1)
                        if let loaded = item.loaded {
                            Text(loaded.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .disabled(item.loaded == nil)
                menu
            }
            if item.isEnabled, let loaded = item.loaded {
                if loaded.supportsArea {
                    Picker("Область", selection: areaBinding) {
                        ForEach(CustomEffect.Area.allCases, id: \.self) { area in
                            Text(area.title).tag(area)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                ForEach(loaded.parameters) { parameter in
                    if parameter.options.isEmpty {
                        LabeledContent(parameter.title) {
                            Slider(value: binding(parameter), in: parameter.range)
                        }
                    } else {
                        Picker(parameter.title, selection: binding(parameter)) {
                            ForEach(Array(parameter.options.enumerated()), id: \.offset) { index, option in
                                Text(option).tag(Double(index))
                            }
                        }
                    }
                }
            }
            if let problem = viewModel.problem(item) {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .alert("Имя эффекта", isPresented: $isRenaming) {
            TextField("Имя", text: $newName)
            Button("Переименовать") { viewModel.rename(item, to: newName) }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить «\(item.effect.name)»?", isPresented: $isRemoving) {
            Button("Удалить", role: .destructive) { viewModel.remove(item) }
        } message: {
            Text("Копия эффекта в приложении удалится, исходный файл останется")
        }
    }
}

// MARK: - Private

private extension CustomEffectRow {
    var menu: some View {
        Menu {
            Button("Переименовать…") {
                newName = item.effect.name
                isRenaming = true
            }
            .disabled(item.loaded == nil)
            Button("Экспорт…") { export() }
                .disabled(item.loaded == nil)
            Divider()
            Button("Выше") { viewModel.move(item, offset: -1) }
                .disabled(viewModel.neighbour(of: item, offset: -1) == nil)
            Button("Ниже") { viewModel.move(item, offset: 1) }
                .disabled(viewModel.neighbour(of: item, offset: 1) == nil)
            Divider()
            Button("Удалить…", role: .destructive) { isRemoving = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Действия с эффектом")
    }

    var enabledBinding: Binding<Bool> {
        Binding {
            item.isEnabled && item.loaded != nil
        } set: { isEnabled in
            viewModel.setEnabled(isEnabled, for: item)
        }
    }

    var areaBinding: Binding<CustomEffect.Area> {
        Binding {
            item.effect.area
        } set: { area in
            viewModel.setArea(area, for: item)
        }
    }

    func binding(_ parameter: EffectParameter) -> Binding<Double> {
        Binding {
            viewModel.value(of: parameter, in: item)
        } set: { value in
            viewModel.setParameter(parameter, to: value, for: item)
        }
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: EffectPackage.fileExtension)].compactMap { $0 }
        panel.nameFieldStringValue = item.effect.name
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        viewModel.export(item, to: url)
    }
}

/// Превью до применения: кадр сейчас и он же с новым эффектом.
private struct EffectImportSheet: View {
    let viewModel: CustomEffectsViewModel
    let pending: EffectLibrary.PendingImport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Добавить эффект?").font(.headline)
            HStack(spacing: 12) {
                side("Сейчас", pending.preview?.original)
                side("С эффектом", pending.preview?.result)
            }
            if pending.isTestCard {
                Text("Камера не даёт кадров — превью на рисованном кадре")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !viewModel.pendingFormats.isEmpty {
                Picker("Использовать как", selection: formatBinding) {
                    ForEach(viewModel.pendingFormats) { format in
                        Text(format.title).tag(format.id)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.isImporting)
            }
            ForEach(warnings, id: \.self) { warning in
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            TextField("Имя", text: Binding {
                viewModel.pending?.name ?? pending.name
            } set: { name in
                viewModel.renamePending(name)
            })
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { viewModel.cancelImport() }
                    .keyboardShortcut(.cancelAction)
                Button("Добавить") { viewModel.confirmImport() }
                    .keyboardShortcut(.defaultAction)
            }
            // Пока файл открывается другим форматом, добавлять нечего.
            .disabled(viewModel.isImporting)
        }
        .padding(16)
        .frame(width: 640)
    }
}

// MARK: - Private

private extension EffectImportSheet {
    /// Чего не хватает источнику и что сказал формат (картинка уменьшена).
    var warnings: [String] {
        [viewModel.pendingProblem(pending)].compactMap { $0 } + pending.loaded.notices
    }

    var formatBinding: Binding<String> {
        Binding {
            pending.format ?? ""
        } set: { format in
            viewModel.choosePendingFormat(format)
        }
    }

    func side(_ title: String, _ image: CGImage?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            ZStack {
                Rectangle().fill(.black)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Text("Превью не получилось").foregroundStyle(.secondary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

#if DEBUG
/// Превью «Свои эффекты (отладка)» (только в окне, не в звонок): время каждого эффекта, кадра целиком и мимика.
struct CustomEffectsDebugOverlay: View {
    let viewModel: CustomEffectsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(viewModel.debugLines.enumerated()), id: \.offset) { _, line in
                Text(line).lineLimit(1)
            }
            ForEach(viewModel.rigBars) { bar in
                HStack(spacing: 4) {
                    Text(bar.id).frame(width: 74, alignment: .leading)
                    // Полоска идёт от нуля: у величин со знаком он в середине.
                    GeometryReader { geometry in
                        let zero = bar.isSigned ? 0.5 : 0, end = bar.isSigned ? (bar.value + 1) / 2 : bar.value
                        Rectangle()
                            .fill(.green)
                            .frame(width: max(abs(end - zero) * geometry.size.width, 1))
                            .offset(x: min(zero, end) * geometry.size.width)
                    }
                    .frame(width: 80, height: 6)
                    .background(.white.opacity(0.2))
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(viewModel.isOverBudget ? .orange : .white)
        .padding(4)
        .background(.black.opacity(0.7))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .allowsHitTesting(false)
    }
}
#endif
