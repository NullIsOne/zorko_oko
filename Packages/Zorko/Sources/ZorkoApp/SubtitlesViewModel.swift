import CoreGraphics
import Foundation
import Observation
import ZorkoProcessing

/// Модель раздела «Субтитры» окна «Эффекты» и строки в панели: зависимости через `init`, без SwiftUI.
@MainActor @Observable
public final class SubtitlesViewModel {
    /// Шрифт «системный» в списке выбора.
    public static let systemFontID = ""

    /// Установленные шрифты (по семейству), первым — системный; список собирается один раз.
    public static let fontChoices: [(id: String, title: String)] = [(id: systemFontID, title: "Системный")]
        + OverlayFont.available().map { (id: $0.name, title: $0.family) }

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
    public var permissionText: String { controller.permissionStatusText }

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
