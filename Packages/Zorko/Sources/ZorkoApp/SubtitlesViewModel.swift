import CoreGraphics
import Foundation
import Observation
import ZorkoProcessing
import ZvonkoSpeech

/// Модель раздела «Субтитры» окна «Эффекты» и строки в панели: зависимости через `init`, без SwiftUI.
@MainActor @Observable
public final class SubtitlesViewModel {
    /// Шрифт «системный» в списке выбора.
    public static let systemFontID = ""

    /// Установленные шрифты (по семейству), первым — системный; список собирается один раз.
    public static let fontChoices: [(id: String, title: String)] = [(id: systemFontID, title: "Системный")]
        + OverlayFont.available().map { (id: $0.name, title: $0.family) }

    /// Превью «Субтитры (отладка)» поверх превью окна (только в окне, в звонок не идёт).
    public var showsDebug = false
    /// Остановленная, но ещё не сохранённая «Запись речи для разбора».
    public private(set) var pendingRecording: SpeechRecorder?
    /// Что с записью: сколько записано, куда сохранено или почему не сохранилось.
    public private(set) var recordingMessage: String?

    @ObservationIgnored private let controller: SubtitleController

    public init(controller: SubtitleController) {
        self.controller = controller
    }

    public var enabled: Bool {
        get { controller.settings.enabled }
        set { controller.settings.enabled = newValue }
    }

    public var language: SubtitleLanguage {
        get { controller.settings.language }
        set { controller.settings.language = newValue }
    }

    public var languages: [SubtitleLanguage] { SubtitleLanguage.allCases }

    /// PostScript-имя шрифта; `systemFontID` — системный.
    public var fontID: String {
        get { controller.settings.style.font.name ?? Self.systemFontID }
        set { controller.settings.style.font.name = newValue == Self.systemFontID ? nil : newValue }
    }

    public var bold: Bool {
        get { controller.settings.style.font.bold }
        set { controller.settings.style.font.bold = newValue }
    }

    public var fonts: [(id: String, title: String)] { Self.fontChoices }

    public var size: Double {
        get { controller.settings.style.size }
        set { controller.settings.style.size = newValue }
    }

    public var sizeRange: ClosedRange<Double> { SubtitleStyle.sizeRange }

    public var textColor: CGColor {
        get { controller.settings.style.textColor.cgColor }
        set { controller.settings.style.textColor = OverlayColor(newValue, alpha: 1) }
    }

    /// Цвет плашки без прозрачности (она — отдельным ползунком).
    public var plateColor: CGColor {
        get { controller.settings.style.plateColor.withAlpha(1).cgColor }
        set { controller.settings.style.plateColor = OverlayColor(newValue, alpha: plateOpacity) }
    }

    public var plateOpacity: Double {
        get { controller.settings.style.plateColor.alpha }
        set { controller.settings.style.plateColor.alpha = min(max(newValue, 0), 1) }
    }

    public var position: SubtitlePosition {
        get { controller.settings.style.position }
        set { controller.settings.style.position = newValue }
    }

    /// «Буквы изо рта»: новое слово вылетает изо рта и падает на место в строке.
    public var lettersFromMouth: Bool {
        get { controller.settings.style.lettersFromMouth }
        set { controller.settings.style.lettersFromMouth = newValue }
    }

    public nonisolated static func title(of position: SubtitlePosition) -> String {
        switch position {
        case .bottom: "Внизу"
        case .top: "Вверху"
        }
    }

    /// «Субтитры: вкл / выкл» в панели.
    public var statusText: String { controller.statusText }
    public var isRunning: Bool { controller.state == .running }
    /// Что не так и что сделать; nil — всё в порядке.
    public var problem: String? { controller.problem }
    /// Рядом с ошибкой — «Настройки…» (разрешение) или «Повторить» (загрузка модели).
    public var problemOpensSettings: Bool { controller.problemAction == .settings }
    /// Пока качается модель: доля 0…1 и почему субтитров нет; nil — не качается.
    public var downloadProgress: Double? {
        if case let .downloading(fraction) = controller.state {
            return fraction
        }
        return nil
    }

    public var downloadText: String? { controller.downloadText }

    public func retry() {
        controller.retry()
    }
    public var permissionText: String { controller.permissionStatusText }

    // MARK: - Отладка

    /// Промежуточный текст (пусто после финала).
    public var debugPartial: String { controller.lastPartial?.text ?? "" }
    /// Последняя финальная фраза.
    public var debugFinal: String { controller.lastFinal?.text ?? "" }

    /// «ru · уверенность ru 0,82, en 0,41 · по уверенности» — как выбран язык последней фразы.
    public var debugLanguage: String {
        guard let final = controller.lastFinal else {
            return "язык: —"
        }
        var parts = [final.language.rawValue]
        if let decision = final.decision {
            let confidence = SpeechLanguage.allCases.compactMap { language in
                decision.confidence[language].map { String(format: "%@ %.2f", language.rawValue, $0) }
            }
            if !confidence.isEmpty {
                parts.append("уверенность " + confidence.joined(separator: ", "))
            }
            let text = SpeechLanguage.allCases.compactMap { language in
                decision.textScore[language].map { String(format: "%@ %.2f", language.rawValue, $0) }
            }
            if !text.isEmpty {
                parts.append("текст " + text.joined(separator: ", "))
            }
            parts.append(Self.title(of: decision.reason))
        }
        return parts.joined(separator: " · ")
    }

    /// «задержка 420 мс · средняя 510 мс».
    public var debugLatency: String {
        let last = controller.lastLatency.map { String(format: "%.0f мс", $0 * 1000) } ?? "—"
        let average = controller.stats.averageLatency.map { String(format: "%.0f мс", $0 * 1000) } ?? "—"
        return "задержка \(last) · средняя \(average)"
    }

    /// «буквы: в полёте 12 · рот 0,52 0,41 · летели 30, без полёта 5 (последнее: нет лица) · рендер 0,8 мс,
    /// худший 1,6 мс».
    public var debugLetters: String {
        Self.lettersLine(controller.letterStats)
    }

    public nonisolated static func lettersLine(_ stats: SubtitleLetterStats) -> String {
        let mouth = stats.mouth.map { String(format: "рот %.2f %.2f", $0.x, $0.y) } ?? "рта нет"
        let words = stats.words
        let skipped = words.lastSkip.map { "без полёта \(words.skipped) (последнее: \($0.rawValue))" }
            ?? "без полёта 0"
        return String(format: "буквы: в полёте %d · %@ · летели %d, %@ · рендер %.1f мс, худший %.1f мс",
                      stats.flying, mouth, words.launched, skipped, stats.renderAverage * 1000, stats.renderWorst * 1000)
    }

    /// «Фраз 12 · язык неверно 1».
    public var statsLine: String {
        "Фраз \(controller.stats.phrases) · язык неверно \(controller.stats.wrongLanguage)"
    }

    public func markWrongLanguage() {
        controller.markWrongLanguage()
    }

    public func resetStats() {
        controller.resetStats()
    }

    public var isRecording: Bool { controller.recordedSeconds != nil }
    public var hasPendingRecording: Bool { pendingRecording != nil }

    public var recordingStatus: String? {
        controller.recordedSeconds.map { seconds in
            String(format: "Запись %d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        }
    }

    public func startRecording() {
        pendingRecording = nil
        recordingMessage = nil
        controller.startRecording()
    }

    /// Остановить запись; дальше — выбор папки и `savePendingRecording`.
    public func stopRecording() {
        pendingRecording = controller.stopRecording()
        if let recorder = pendingRecording {
            recordingMessage = String(format: "Записано %.0f с, фраз %d — выберите папку вне репозитория",
                                      recorder.duration, recorder.snapshot.recording.finals.count)
        }
    }

    public func savePendingRecording(to folder: URL) {
        guard let recorder = pendingRecording else {
            return
        }
        do {
            recordingMessage = "Сохранено: \(try recorder.save(to: folder).path)"
            pendingRecording = nil
        } catch {
            recordingMessage = "Не сохранилось: \(error.localizedDescription)"
        }
    }

    public nonisolated static func title(of reason: LanguageDecision.Reason) -> String {
        switch reason {
        case .single: "один распознаватель"
        case .confidence: "по уверенности"
        case .text: "по тексту"
        case .previous: "прежний"
        case .coverage: "по числу слов"
        }
    }

    /// Открыть Системные настройки (разрешение не дали).
    public func openPermissionSettings() {
        controller.requestPermission()
    }
}

public extension OverlayColor {
    /// Цвет из `CGColor` любого пространства (переводится в sRGB); `alpha` — своя.
    init(_ color: CGColor, alpha: Double) {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            color.converted(to: $0, intent: .defaultIntent, options: nil)
        } ?? color
        let components = srgb.components ?? [1, 1, 1, 1]
        if components.count >= 3 {
            self.init(red: Double(components[0]), green: Double(components[1]), blue: Double(components[2]), alpha: alpha)
        } else {
            let gray = Double(components.first ?? 1)
            self.init(red: gray, green: gray, blue: gray, alpha: alpha)
        }
    }
}
