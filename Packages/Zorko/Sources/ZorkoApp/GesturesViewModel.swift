import CoreGraphics
import Foundation
import Observation
import ZorkoGestures
import ZorkoProcessing

/// Модель раздела «Жесты» окна «Эффекты» и превью «Скелет»: зависимости через `init`, без SwiftUI.
@MainActor @Observable
public final class GesturesViewModel {
    /// В звонок идёт вебка: руки видит Kinect в фоне.
    public static let webcamHint = "В звонок идёт вебка: руки видит Kinect, реакции — снизу по центру кадра"
    /// Датчик теряет Kinect, пока работает вебка.
    public static let usbHint = "Kinect пропадает, пока работает вебка: им не хватает одного USB. Подключите вебку "
        + "к другому порту Mac, не через тот же хаб, что и Kinect"

    /// Превью «Скелет»: руки, тело и зона поверх превью (только в окне, в звонок не идёт). При вебке —
    /// во врезке на кадре Kinect.
    public var showsSkeleton = false {
        didSet {
            sensor?.isWanted = showsSkeleton
        }
    }
    /// Остановленная, но ещё не сохранённая «Запись жестов для разбора».
    public private(set) var pendingRecording: GestureRecording?
    /// Что с записью: сколько записано, куда сохранено или почему не сохранилось.
    public private(set) var recordingMessage: String?

    @ObservationIgnored private let gestures: GestureController
    @ObservationIgnored private let effects: EffectsController
    @ObservationIgnored private let output: OutputController
    @ObservationIgnored private let sources: SourceManager?
    @ObservationIgnored private let sensor: SensorPreview?
    @ObservationIgnored private let drawing: DrawingController?
    @ObservationIgnored private let palmItem: PalmItemController?

    public init(gestures: GestureController, effects: EffectsController, output: OutputController,
                sources: SourceManager? = nil, sensor: SensorPreview? = nil, drawing: DrawingController? = nil,
                palmItem: PalmItemController? = nil) {
        self.gestures = gestures
        self.effects = effects
        self.output = output
        self.sources = sources
        self.sensor = sensor
        self.drawing = drawing
        self.palmItem = palmItem
    }

    public var enabled: Bool {
        get { gestures.settings.enabled }
        set { gestures.settings.enabled = newValue }
    }

    /// Жесты в 0.5 видит только Kinect (по глубине зона надёжнее, чем по точкам вебки); при вебке он работает
    /// датчиком в фоне.
    public var hint: String? {
        if effects.sourceHasDepth {
            return nil
        }
        return sources?.sensorLosesKinect == true ? Self.usbHint : Self.webcamHint
    }

    /// «Скелет» во врезке на кадре Kinect: в звонок идёт вебка, точки Kinect с её превью не совпадают.
    public var showsSensorInset: Bool { showsSkeleton && !effects.sourceHasDepth }

    /// Кадр Kinect-датчика для врезки; nil — кадров ещё нет.
    public var sensorImage: CGImage? { sensor?.image }

    /// Жесты в окне: включён ли и что делает.
    public var gesturesInOrder: [Gesture] { Gesture.allCases }

    public func binding(for gesture: Gesture) -> GestureBinding {
        gestures.settings.bindings[gesture]
    }

    public func setEnabled(_ enabled: Bool, for gesture: Gesture) {
        gestures.settings.bindings[gesture].enabled = enabled
    }

    public func setAction(_ action: GestureAction, for gesture: Gesture) {
        gestures.settings.bindings[gesture].action = action
    }

    /// Название жеста в окне.
    public nonisolated static func title(of gesture: Gesture) -> String {
        switch gesture {
        case .thumbsUp: "👍 Лайк"
        case .victory: "✌️ Победа"
        case .heart: "🫶 Сердечко"
        case .count: "1–10 Счёт на пальцах"
        case .swipeLeft: "⬅️ Свайп влево"
        case .swipeRight: "➡️ Свайп вправо"
        case .burger: "🍔 Бургер в руках"
        case .clap: "👏 Хлопок"
        case .palmItem: "🫴 Что-то на ладошке"
        }
    }

    /// Время удержания, с.
    public var holdTime: Double {
        get { gestures.settings.holdTime }
        set { gestures.settings.holdTime = newValue }
    }

    public var holdTimeRange: ClosedRange<Double> { GestureSettings.holdTimeRange }

    /// Последний шаг распознавания для «Скелета»; nil — жесты выключены или рук ещё не искали.
    public var step: GestureStep? { gestures.lastStep }

    /// Размер кадра источника: точки рук — в его долях, а превью показывает кадр, обрезанный до 16:9.
    public var inputSize: CGSize {
        CGSize(width: output.stats.inputWidth, height: output.stats.inputHeight)
    }

    /// Превью зеркальное — скелет и врезка Kinect отражаются вместе с ним (подписи — нет).
    public var mirrorsPreview: Bool { output.mirrorsPreview }

    /// Строка состояния «Скелета»: сколько пальцев, какая поза, удержание и почему не сработало.
    public var skeletonStatus: String {
        guard enabled else {
            return "Жесты выключены"
        }
        guard let step else {
            return "Ищем руки…"
        }
        let status = Self.status(step, holdTime: gestures.settings.configuration.holdTime)
        return drawing?.status.map { $0 + " · " + status } ?? status
    }

    // MARK: - Предмет на ладони

    /// Что ещё не так с предметом: картинка не выбралась или пропала.
    public private(set) var palmMessage: String?

    /// Эмодзи на ладони (первый символ поля).
    public var palmEmoji: String {
        get { gestures.settings.palmItem.emoji }
        set { palmItem?.setEmoji(newValue) }
    }

    /// Своя картинка для превью; nil — эмодзи.
    public var palmImage: CGImage? { palmItem?.image?.image }

    /// Своя картинка выбрана (даже если не читается) — можно сбросить.
    public var hasPalmImage: Bool { gestures.settings.palmItem.imagePath != nil }

    public var palmFailure: String? { palmMessage ?? palmItem?.failure }

    public func importPalmImage(from url: URL) {
        do {
            try palmItem?.importImage(from: url)
            palmMessage = nil
        } catch {
            palmMessage = error.localizedDescription
        }
    }

    public func resetPalmImage() {
        palmItem?.resetImage()
        palmMessage = nil
    }

    // MARK: - Рисование

    /// Идёт рисование (кнопка в панели); включается, только пока включены жесты.
    public var isDrawing: Bool {
        get { drawing?.isOn ?? false }
        set { drawing?.setOn(newValue && enabled) }
    }

    /// Рисовать можно, пока включены жесты.
    public var canDraw: Bool { enabled && drawing != nil }

    /// Шрифт цифр счёта: PostScript-имя, `SubtitlesViewModel.systemFontID` — системный.
    public var numberFontID: String {
        get { gestures.settings.reactionStyle.numberFont.name ?? SubtitlesViewModel.systemFontID }
        set { gestures.settings.reactionStyle.numberFont.name = newValue == SubtitlesViewModel.systemFontID ? nil : newValue }
    }

    public var numberFonts: [(id: String, title: String)] { SubtitlesViewModel.fontChoices }

    /// Цвет цифр счёта.
    public var numberColor: CGColor {
        get { gestures.settings.reactionStyle.numberColor.cgColor }
        set { gestures.settings.reactionStyle.numberColor = OverlayColor(newValue, alpha: 1) }
    }

    public var drawingColor: CGColor {
        get { gestures.settings.drawing.color.cgColor }
        set { updateDrawing { $0.color = OverlayColor(newValue, alpha: 1) } }
    }

    /// Толщина линии — доля высоты кадра.
    public var drawingWidth: Double {
        get { gestures.settings.drawing.width }
        set { updateDrawing { $0.width = newValue } }
    }

    public var drawingWidthRange: ClosedRange<Double> { DrawingSettings.widthRange }

    /// Задержка подъёма пера, с.
    public var penLiftDelay: Double {
        get { gestures.settings.drawing.liftDelay }
        set { updateDrawing { $0.liftDelay = newValue } }
    }

    public var penLiftDelayRange: ClosedRange<Double> { DrawingSettings.liftDelayRange }

    /// Рисунок отражается, чтобы собеседник читал надписи (линия тогда уходит от пальца).
    public var mirroredForViewer: Bool {
        get { gestures.settings.drawing.mirroredForViewer }
        set { updateDrawing { $0.mirroredForViewer = newValue } }
    }

    /// Счётчик сеанса (Debug): по строке на жест.
    public var tallyLines: [String] {
        gestures.tallies.values.sorted { $0.label < $1.label }.map(Self.line)
    }

    public func resetTallies() {
        gestures.resetTallies()
    }

    // MARK: - Запись жестов для разбора

    public var isRecording: Bool { gestures.recordedSeconds != nil }

    /// Писать можно, пока жесты включены.
    public var canRecord: Bool { enabled && !isRecording }

    /// «Запись 1:05» во время записи.
    public var recordingStatus: String? {
        gestures.recordedSeconds.map { seconds in
            String(format: "Запись %d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        }
    }

    public func startRecording() {
        pendingRecording = nil
        recordingMessage = nil
        gestures.startRecording()
    }

    /// Остановить запись; дальше — выбор папки и `savePendingRecording`.
    public func stopRecording() {
        pendingRecording = gestures.stopRecording()
        if let recording = pendingRecording {
            recordingMessage = String(format: "Записано %.0f с, %d кадров — выберите папку", recording.duration,
                                      recording.frames.count)
        }
    }

    public func savePendingRecording(to folder: URL) {
        guard let recording = pendingRecording else {
            return
        }
        do {
            recordingMessage = "Сохранено: \(try GestureController.save(recording, to: folder).path)"
            pendingRecording = nil
        } catch {
            recordingMessage = "Не сохранилось: \(error.localizedDescription)"
        }
    }

    /// «поза ✌️ · пальцев 2 · 0,20/0,30 с · не удержан» — для «Скелета». Поза первой: она и сработает,
    /// а пальцы — подсказка, правильно ли видна каждая рука.
    public nonisolated static func status(_ step: GestureStep, holdTime: Double) -> String {
        var parts: [String] = []
        if let held = step.held {
            parts.append("сработал \(held.label)")
        } else if let pose = step.pose {
            parts.append("поза \(pose.label)")
        }
        parts.append(step.hands.isEmpty ? "рук нет" : "пальцев \(step.fingerCount)")
        if step.held == nil, step.pose != nil, step.candidate != nil {
            parts.append(String(format: "%.2f/%.2f с", step.holdProgress * holdTime, holdTime))
        }
        if let block = step.block {
            parts.append(block.label)
        }
        if let palm = step.palmBlock {
            parts.append("🫴 " + palm.label)
        }
        if let clap = step.clapBlock {
            parts.append("👏 " + clap.label)
        }
        if let depth = step.body?.depth {
            parts.append(String(format: "тело %.0f см", depth * 100))
        }
        return parts.joined(separator: " · ")
    }

    /// Подпись руки: форма, пальцы, уверенность Vision, глубина ладони и насколько она ближе тела.
    public nonisolated static func label(for hand: HandReading) -> String {
        var parts: [String] = []
        if let shape = hand.shape {
            parts.append("\(title(of: shape.kind)) \(shape.count)")
        } else {
            parts.append("?")
        }
        parts.append(String(format: "%.0f%%", hand.pose.confidence * 100))
        if let depth = hand.pose.depth {
            let ahead = hand.ahead.map { String(format: " (−%.0f)", $0 * 100) } ?? ""
            parts.append(String(format: "%.0f см", depth * 100) + ahead)
        }
        if hand.tooSmall {
            parts.append("мала")
        }
        return parts.joined(separator: " · ")
    }

    public nonisolated static func title(of kind: HandShape.Kind) -> String {
        switch kind {
        case .thumbsUp: "👍"
        case .victory: "✌️"
        case .openPalm: "ладонь"
        case .fist: "кулак"
        case .pointing: "☝️"
        case .other: "—"
        }
    }
}

// MARK: - Private

private extension GesturesViewModel {
    func updateDrawing(_ change: (inout DrawingSettings) -> Void) {
        change(&gestures.settings.drawing)
        drawing?.apply(gestures.settings.drawing)
    }

    static func line(_ tally: GestureTally) -> String {
        guard tally.rejectedTotal > 0 else {
            return "\(tally.label): сработал \(tally.fired)"
        }
        let reasons = tally.rejected.sorted { $0.value > $1.value }.map { "\($0.key.label) \($0.value)" }
        return "\(tally.label): сработал \(tally.fired), отсечён \(tally.rejectedTotal) (\(reasons.joined(separator: ", ")))"
    }
}
