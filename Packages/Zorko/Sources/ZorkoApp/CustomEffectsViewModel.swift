import CoreGraphics
import Foundation
import Observation
import ZorkoEffects
import ZorkoProcessing

/// Модель раздела «Свои эффекты» окна «Эффекты»: список библиотеки плюс то, что умеет текущий источник.
@MainActor @Observable
public final class CustomEffectsViewModel {
    public typealias Item = EffectLibrary.Item

    @ObservationIgnored private let library: EffectLibrary
    @ObservationIgnored private let effects: EffectsController

    public init(library: EffectLibrary, effects: EffectsController) {
        self.library = library
        self.effects = effects
    }

    public var items: [Item] { library.items }
    public var pending: EffectLibrary.PendingImport? { library.pending }
    public var isImporting: Bool { library.isImporting }
    public var errorMessage: String? { library.errorMessage }
    public var importTypes: [String] { library.importTypes }
    public var samples: [EffectSample] { library.samples }
    public var canGroup: Bool { library.canGroup }

    /// Почему эффект сейчас не виден в кадре: сломан или источнику чего-то не хватает; nil — всё в порядке.
    public func problem(_ item: Item) -> String? {
        item.failure ?? item.loaded.flatMap(unavailableReason)
    }

    /// Почему новый эффект не будет виден с этим источником.
    public func pendingProblem(_ pending: EffectLibrary.PendingImport) -> String? {
        unavailableReason(pending.loaded)
    }

    public func value(of parameter: EffectParameter, in item: Item) -> Double {
        parameter.value(in: item.effect.references.first?.parameters ?? [:])
    }

    // MARK: - Действия

    public func open(_ urls: [URL]) {
        Task { await library.open(urls) }
    }

    public func add(_ sample: EffectSample) {
        Task { await library.open(sample) }
    }

    public func renamePending(_ name: String) {
        library.renamePending(name)
    }

    public func confirmImport() {
        Task { await library.confirmImport() }
    }

    public func cancelImport() {
        Task { await library.cancelImport() }
    }

    public func setEnabled(_ enabled: Bool, for item: Item) {
        library.setEnabled(enabled, for: item.id)
    }

    public func setArea(_ area: CustomEffect.Area, for item: Item) {
        library.setArea(area, for: item.id)
    }

    public func setParameter(_ parameter: EffectParameter, to value: Double, for item: Item) {
        library.setParameter(parameter, to: value, for: item.id)
    }

    public func rename(_ item: Item, to name: String) {
        library.rename(item.id, to: name)
    }

    public func remove(_ item: Item) {
        library.remove(item.id)
    }

    public func export(_ item: Item, to url: URL) {
        library.export(item.id, to: url)
    }

    public func groupEnabled() {
        library.groupEnabled(name: "Набор")
    }

    /// Перетащили строку `id` на строку `target`.
    public func move(_ id: String, onto target: Item) -> Bool {
        guard let id = UUID(uuidString: id), items.contains(where: { $0.id == id }) else {
            return false
        }
        library.move(id, to: target.id)
        return true
    }

    /// Соседняя строка выше (−1) или ниже (1); nil — двигать некуда.
    public func neighbour(of item: Item, offset: Int) -> Item? {
        guard let index = items.firstIndex(where: { $0.id == item.id }), items.indices.contains(index + offset) else {
            return nil
        }
        return items[index + offset]
    }

    public func move(_ item: Item, offset: Int) {
        if let target = neighbour(of: item, offset: offset) {
            library.move(item.id, to: target.id)
        }
    }
}

// MARK: - Private

private extension CustomEffectsViewModel {
    func unavailableReason(_ loaded: LoadedEffect) -> String? {
        loaded.capabilities.subtracting(effects.configuration.availableCapabilities).missingReason
    }
}
