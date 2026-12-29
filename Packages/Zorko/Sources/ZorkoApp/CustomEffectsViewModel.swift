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
    @ObservationIgnored private let output: OutputController
    @ObservationIgnored private let capture: any FrameCapturing

    /// Итог «Кадра-образца».
    public private(set) var sampleMessage: String?

    public init(library: EffectLibrary, effects: EffectsController, output: OutputController, capture: any FrameCapturing) {
        self.library = library
        self.effects = effects
        self.output = output
        self.capture = capture
    }

    public var items: [Item] { library.items }
    public var pending: EffectLibrary.PendingImport? { library.pending }
    public var isImporting: Bool { library.isImporting }
    public var errorMessage: String? { library.errorMessage }
    public var importTypes: [String] { library.importTypes }
    public var samples: [EffectSample] { library.samples }
    public var pendingFormats: [EffectLibrary.FormatChoice] { library.pendingFormats }
    public var canGroup: Bool { library.canGroup }

    /// Почему эффект сейчас не виден в кадре: сломан, выключился сам или источнику чего-то не хватает; nil — всё в порядке.
    public func problem(_ item: Item) -> String? {
        item.failure ?? item.stopReason ?? item.loaded.flatMap(unavailableReason)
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

    public func choosePendingFormat(_ format: String) {
        Task { await library.choosePendingFormat(format) }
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

    // MARK: - Отладка

    /// «Свои эффекты (отладка)»: время каждого эффекта поверх превью.
    public var showsDebug: Bool {
        get { output.measuresEffects }
        set { output.measuresEffects = newValue }
    }

    /// Строки замера: эффекты по порядку и кадр целиком против бюджета.
    public var debugLines: [String] {
        guard let times = output.effectTimes else {
            return ["Свои эффекты: замер…"]
        }
        let effects = times.effects.map { String(format: "%@: %.1f мс", $0.name, $0.duration * 1000) }
        return (effects.isEmpty ? ["Своих эффектов в кадре нет"] : effects)
            + [String(format: "Кадр целиком: %.1f из %.0f мс", times.frame * 1000, FramePipeline.EffectTimes.budget * 1000)]
    }

    /// Полоска мимики: −1…1 от середины или 0…1 от края.
    public struct RigBar: Identifiable, Equatable, Sendable {
        /// Подпись.
        public let id: String
        public let value: Double
        public let isSigned: Bool
    }

    /// Мимика аватара полосками; пусто — лица нет или аватар не включён.
    public var rigBars: [RigBar] {
        guard let rig = output.avatarRig else {
            return []
        }
        let open = [("Левый глаз", rig.leftEyeOpen), ("Правый глаз", rig.rightEyeOpen), ("Рот", rig.mouthOpen),
                    ("Видимость", rig.opacity)]
        // Углы — в долях 45°.
        let turns = [("Взгляд ↔", Double(rig.gaze.x)), ("Взгляд ↕", Double(rig.gaze.y)), ("Брови", rig.browRaise),
                     ("Наклон", rig.roll / (.pi / 4)), ("Поворот", rig.yaw / (.pi / 4)), ("Кивок", rig.pitch / (.pi / 4))]
        return open.map { RigBar(id: $0.0, value: $0.1, isSigned: false) }
            + turns.map { RigBar(id: $0.0, value: min(max($0.1, -1), 1), isSigned: true) }
    }

    public var isOverBudget: Bool {
        (output.effectTimes?.frame ?? 0) > FramePipeline.EffectTimes.budget
    }

    /// «Кадр-образец»: текущий кадр, маска и глубина — в папку вне репозитория.
    public func saveSample(to folder: URL) async {
        guard let captured = await capture.captureFrame() else {
            sampleMessage = "Камера не даёт кадров"
            return
        }
        do {
            let url = try await Task.detached { try EffectFrameSample.save(captured, to: folder) }.value
            let parts = ["кадр", captured.frame.personMask == nil ? nil : "маска", captured.frame.depth == nil ? nil : "глубина"]
            sampleMessage = "Сохранено (\(parts.compactMap { $0 }.joined(separator: ", "))): \(url.path)"
        } catch {
            sampleMessage = "Не сохранилось: \(error.localizedDescription)"
        }
    }
}

// MARK: - Private

private extension CustomEffectsViewModel {
    func unavailableReason(_ loaded: LoadedEffect) -> String? {
        loaded.capabilities.subtracting(effects.configuration.availableCapabilities).missingReason
    }
}
