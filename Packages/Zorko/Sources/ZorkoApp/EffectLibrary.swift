import CoreGraphics
import Foundation
import Observation
import os
import ZorkoEffects
import ZorkoProcessing

/// Откуда берётся снимок кадра для превью нового эффекта; nil — живых кадров нет.
@MainActor
public protocol FrameCapturing: AnyObject {
    func captureFrame() async -> CapturedFrame?
}

/// Библиотека своих эффектов: файлы в Application Support, порядок и включение, импорт с превью, экспорт.
/// О конкретных форматах не знает — всё через реестр.
@MainActor @Observable
public final class EffectLibrary {
    public struct Item: Equatable, Identifiable {
        public var effect: CustomEffect
        public var isEnabled: Bool
        /// Почему эффект не работает; nil — всё в порядке.
        public var failure: String?
        /// Почему исправный эффект выключился сам: сломался на ходу или слишком медленный.
        public var stopReason: String?
        /// Загруженный эффект; у сломанного — nil.
        public var loaded: LoadedEffect?

        public var id: UUID { effect.id }
        /// Аватар или набор с аватаром; у сломанного неизвестно.
        var isAvatar: Bool { loaded?.isAvatar == true }
    }

    /// Как можно использовать файл: формат из реестра.
    public struct FormatChoice: Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
    }

    /// Новый эффект, который ждёт «Добавить» или «Отмена».
    public struct PendingImport: Identifiable {
        /// Постоянный, пока файл тот же: иначе при смене формата лист превью закрывался бы и открывался заново.
        public let id: UUID
        public var name: String
        public let preview: EffectPreview?
        /// Живого кадра не было — превью на рисованном.
        public let isTestCard: Bool
        let package: EffectPackage
        public let loaded: LoadedEffect
        fileprivate let source: EffectSource

        /// Каким форматом открыт файл.
        public var format: String? { package.effect.references.first?.id }
    }

    public private(set) var items: [Item] = []
    public private(set) var pending: PendingImport?
    /// Файл читается или готовится превью.
    public private(set) var isImporting = false
    /// Почему последнее действие не удалось.
    public private(set) var errorMessage: String?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let store: EffectStore
    @ObservationIgnored private let capture: (any FrameCapturing)?
    @ObservationIgnored private let onChain: (CustomEffectChain) -> Void
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var queue: [EffectSource] = []
    /// Отразить превью, как в окне.
    @ObservationIgnored public var mirrorsPreview: () -> Bool = { false }

    /// `onChain` — куда отдать включённые эффекты по порядку (в приложении — `EffectsController`).
    public init(settings: SettingsStore, registry: EffectFormatRegistry, directory: URL = EffectLibrary.defaultDirectory,
                capture: (any FrameCapturing)? = nil, onChain: @escaping (CustomEffectChain) -> Void) {
        self.settings = settings
        store = EffectStore(directory: directory, registry: registry)
        self.capture = capture
        self.onChain = onChain
    }

    public nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Zorko Oko/Effects", isDirectory: true)
    }

    /// Расширения файлов для «Добавить эффект…».
    public var importTypes: [String] { [EffectPackage.fileExtension] + store.registry.importTypes }
    public var samples: [EffectSample] { store.registry.samples }

    /// Прочитать сохранённые эффекты; разбор — не на главном потоке.
    public func start() {
        guard loading == nil else {
            return
        }
        loading = Task { [store, weak self] in
            let entries = await Task.detached { store.loadAll() }.value
            self?.finishLoading(entries)
        }
    }

    /// Дождаться сохранённых эффектов.
    public func waitUntilLoaded() async {
        await loading?.value
    }

    // MARK: - Импорт

    /// Файлы из «Добавить эффект…» или Finder: по одному, следующий — после «Добавить» или «Отмена».
    public func open(_ urls: [URL]) async {
        queue += urls.map(EffectSource.url)
        await openNext()
    }

    public func open(_ sample: EffectSample) async {
        queue.append(.sample(sample))
        await openNext()
    }

    /// Как ещё можно использовать новый файл: картинка — наложение, трафарет или фон. Выбирать не из чего — пусто.
    public var pendingFormats: [FormatChoice] {
        guard let type = pending?.source.fileType else {
            return []
        }
        let choices = store.registry.formats(importing: type).map { FormatChoice(id: $0.id, title: $0.title) }
        return choices.count > 1 ? choices : []
    }

    /// Открыть новый файл другим форматом: имя и лист остаются, превью и настройки — заново.
    public func choosePendingFormat(_ format: String) async {
        guard let current = pending, !isImporting, current.format != format else {
            return
        }
        isImporting = true
        errorMessage = nil
        do {
            var changed = try await load(current.source, as: format, id: current.id)
            // Пока файл читался, имя могли поменять, а лист — закрыть.
            if let pending, pending.id == current.id {
                changed.name = pending.name
                self.pending = changed
            }
        } catch {
            report(error, action: "import")
        }
        isImporting = false
        if pending == nil {
            await openNext()
        }
    }

    public func renamePending(_ name: String) {
        pending?.name = name
    }

    /// «Добавить»: эффект сохраняется последним в цепочке и сразу включается.
    public func confirmImport() async {
        guard let pending else {
            return
        }
        self.pending = nil
        var package = pending.package
        package.effect.name = pending.name
        do {
            try add(package, loaded: pending.loaded)
        } catch {
            report(error, action: "import")
        }
        await openNext()
    }

    public func cancelImport() async {
        guard pending != nil else {
            return
        }
        pending = nil
        await openNext()
    }

    // MARK: - Действия

    /// Включить или выключить. Аватар на экране один: включённый выключает прежний.
    public func setEnabled(_ enabled: Bool, for id: UUID) {
        change(id) {
            $0.isEnabled = enabled
            if enabled, $0.stopReason != nil {
                // Второй шанс: прошлый отказ забывается.
                $0.stopReason = nil
                $0.loaded = $0.loaded?.restarted()
            }
        }
        if enabled {
            keepOnlyAvatar(id)
        }
        saveSettings()
        publish()
    }

    /// Эффект отказал на ходу: выключить и показать причину. Кадр в звонке остаётся прежним.
    public func stop(_ id: UUID, because error: EffectError) {
        guard items.contains(where: { $0.id == id && $0.isEnabled }) else {
            return
        }
        change(id) {
            $0.isEnabled = false
            $0.stopReason = "Выключен. \(error.localizedDescription)"
        }
        saveSettings()
        publish()
        Self.log.notice("effect stopped: \(error.localizedDescription, privacy: .public)")
    }

    public func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        edit(id) { $0.name = trimmed }
    }

    public func setArea(_ area: CustomEffect.Area, for id: UUID) {
        edit(id) { $0.area = area }
    }

    public func setParameter(_ parameter: EffectParameter, to value: Double, for id: UUID) {
        edit(id) { effect in
            guard case .format(var reference) = effect.content else {
                return
            }
            reference.parameters[parameter.id] = value
            effect.content = .format(reference)
        }
    }

    /// Поставить эффект на место другого: перетаскивание в списке.
    public func move(_ id: UUID, to target: UUID) {
        guard id != target, let from = items.firstIndex(where: { $0.id == id }),
              let to = items.firstIndex(where: { $0.id == target }) else {
            return
        }
        items.insert(items.remove(at: from), at: to)
        saveSettings()
        publish()
    }

    public func remove(_ id: UUID) {
        do {
            try store.remove(id)
            items.removeAll { $0.id == id }
            saveSettings()
            publish()
            errorMessage = nil
            Self.log.notice("effect removed")
        } catch {
            report(error, action: "remove")
        }
    }

    public func export(_ id: UUID, to url: URL) {
        guard let item = items.first(where: { $0.id == id }) else {
            return
        }
        do {
            try store.package(item.effect).archive().write(to: url, options: .atomic)
            errorMessage = nil
            Self.log.notice("effect exported")
        } catch {
            report(error, action: "export")
        }
    }

    /// Включённые эффекты можно собрать в один: их хотя бы два.
    public var canGroup: Bool { working.count > 1 }

    /// Собрать включённые эффекты по порядку в один составной. Исходные остаются в библиотеке выключенными.
    public func groupEnabled(name: String) {
        let members = working
        do {
            let package = EffectPackage.group(try members.map { try store.package($0.effect) }, name: name)
            let loaded = try package.load(store.registry)
            // Проверка размера: составной эффект должен экспортироваться одним файлом.
            _ = try package.archive()
            members.forEach { member in change(member.id) { $0.isEnabled = false } }
            try add(package, loaded: loaded)
        } catch {
            report(error, action: "group")
        }
    }

    public func clearError() {
        errorMessage = nil
    }
}

// MARK: - Private

/// Что просят добавить.
private enum EffectSource: Sendable {
    case url(URL)
    case sample(EffectSample)

    /// Расширение файла пользователя; у примера формат уже выбран.
    var fileType: String? {
        switch self {
        case .url(let url): url.pathExtension
        case .sample: nil
        }
    }

    func open(_ registry: EffectFormatRegistry, as format: String?) throws -> (package: EffectPackage, loaded: LoadedEffect) {
        switch self {
        case .url(let url): try EffectPackage.open(url, registry: registry, as: format)
        case .sample(let sample): try EffectPackage.open(sample.makeFile(), registry: registry, as: format ?? sample.format)
        }
    }
}

private extension EffectLibrary {
    nonisolated static let log = Logger(subsystem: "io.github.nullisone.zorkooko", category: "effects")

    /// Включённые и исправные по порядку.
    var working: [Item] {
        items.filter { $0.isEnabled && $0.loaded != nil }
    }

    /// Порядок — из настроек; эффектов, которых там нет, — в конце по имени.
    func finishLoading(_ entries: [EffectStore.Entry]) {
        let stored = settings.customEffects
        let known = Dictionary(stored.order.enumerated().map { ($1, $0) }) { first, _ in first }
        items = entries.map { entry in
            var item = Item(effect: entry.effect ?? CustomEffect(id: entry.id, name: "Повреждённый эффект", content: .group([])),
                            isEnabled: stored.enabled.contains(entry.id))
            switch entry.result {
            case .success(let loaded):
                item.effect = loaded.effect
                item.loaded = loaded
            case .failure(let error):
                item.failure = error.localizedDescription
                Self.log.notice("effect not loaded: \(error.localizedDescription, privacy: .public)")
            }
            return item
        }
        .sorted { (known[$0.id] ?? .max, $0.effect.name) < (known[$1.id] ?? .max, $1.effect.name) }
        // В настройках могло остаться несколько включённых аватаров: остаётся первый по порядку.
        if let first = working.first(where: \.isAvatar), keepOnlyAvatar(first.id) {
            saveSettings()
        }
        Self.log.notice("effects loaded: \(self.items.count), enabled \(self.working.count)")
        publish()
    }

    /// Следующий файл из очереди: чтение, снимок кадра и превью; отказ — причина в окне и к следующему.
    func openNext() async {
        await waitUntilLoaded()
        guard pending == nil, !isImporting, !queue.isEmpty else {
            return
        }
        isImporting = true
        errorMessage = nil
        while pending == nil, !queue.isEmpty {
            let source = queue.removeFirst()
            do {
                pending = try await load(source)
            } catch {
                report(error, action: "import")
            }
        }
        isImporting = false
    }

    /// Прочитать файл и сделать превью; разбор и рендер — не на главном потоке.
    func load(_ source: EffectSource, as format: String? = nil, id: UUID = UUID()) async throws -> PendingImport {
        let registry = store.registry
        let (package, loaded) = try await Task.detached { try source.open(registry, as: format) }.value
        let live = await capture?.captureFrame()
        let mirrored = live != nil && mirrorsPreview()
        let preview = await Task.detached {
            (live ?? CapturedFrame.testCard()).flatMap { EffectPreview.make(loaded, on: $0, mirrored: mirrored) }
        }.value
        // Сломался уже на превью (завис на GPU) — в звонок такому нельзя.
        if let failure = loaded.failure {
            throw failure
        }
        return PendingImport(id: id, name: uniqueName(package.effect.name), preview: preview, isTestCard: live == nil,
                             package: package, loaded: loaded, source: source)
    }

    /// Новый эффект всегда получает свой id: тот же файл можно добавить дважды.
    func add(_ package: EffectPackage, loaded: LoadedEffect) throws {
        var package = package
        package.effect.id = UUID()
        let name = package.effect.name.trimmingCharacters(in: .whitespacesAndNewlines)
        package.effect.name = uniqueName(name.isEmpty ? "Эффект" : name)
        // Формат мог перевести эффект на новую версию.
        package.effect.content = loaded.effect.content
        try store.add(package)
        items.append(Item(effect: package.effect, isEnabled: true, loaded: loaded.updated(with: package.effect)))
        keepOnlyAvatar(package.effect.id)
        saveSettings()
        publish()
        errorMessage = nil
        let formats = package.effect.references.map(\.id).joined(separator: ", ")
        let bytes = package.files.values.reduce(0) { $0 + $1.count }
        Self.log.notice("effect added: \(formats, privacy: .public), \(bytes) bytes")
    }

    func uniqueName(_ name: String) -> String {
        let taken = Set(items.map(\.effect.name))
        guard taken.contains(name) else {
            return name
        }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0) } ?? name
    }

    /// Если это аватар (или набор с аватаром) — выключить остальные. true — было что выключать.
    @discardableResult
    func keepOnlyAvatar(_ id: UUID) -> Bool {
        guard items.contains(where: { $0.id == id && $0.isAvatar }) else {
            return false
        }
        let others = working.filter { $0.id != id && $0.isAvatar }
        for other in others {
            change(other.id) { $0.isEnabled = false }
        }
        if !others.isEmpty {
            Self.log.notice("only one avatar at a time: \(others.count) turned off")
        }
        return !others.isEmpty
    }

    func change(_ id: UUID, _ body: (inout Item) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            body(&items[index])
        }
    }

    /// Изменить описание исправного эффекта и сохранить. Сломанный не трогаем: в файле может быть новая версия.
    func edit(_ id: UUID, _ body: (inout CustomEffect) -> Void) {
        guard let item = items.first(where: { $0.id == id }), let loaded = item.loaded else {
            return
        }
        var effect = item.effect
        body(&effect)
        guard effect != item.effect else {
            return
        }
        change(id) {
            $0.effect = effect
            $0.loaded = loaded.updated(with: effect)
        }
        publish()
        do {
            try store.saveDescription(effect)
        } catch {
            report(error, action: "save")
        }
    }

    func saveSettings() {
        var stored = CustomEffectSettings()
        stored.order = items.map(\.id)
        stored.enabled = Set(items.filter(\.isEnabled).map(\.id))
        settings.customEffects = stored
    }

    func publish() {
        onChain(CustomEffectChain(working.compactMap(\.loaded)))
    }

    func report(_ error: Error, action: String) {
        errorMessage = error.localizedDescription
        Self.log.notice("effect \(action, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
    }
}
