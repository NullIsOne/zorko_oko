import CoreGraphics
import CoreText
import Foundation

/// Цвет надписи в кадре: красный, зелёный, синий и непрозрачность, 0…1.
public struct OverlayColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let white = OverlayColor(red: 1, green: 1, blue: 1)
    public static let black = OverlayColor(red: 0, green: 0, blue: 0)

    public var cgColor: CGColor {
        CGColor(red: clamped(red), green: clamped(green), blue: clamped(blue), alpha: clamped(alpha))
    }

    public func withAlpha(_ alpha: Double) -> OverlayColor {
        OverlayColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

/// Шрифт надписи в кадре: системный (по умолчанию) или установленный по PostScript-имени.
public struct OverlayFont: Codable, Equatable, Hashable, Sendable {
    /// PostScript-имя; nil — системный.
    public var name: String?
    public var bold: Bool

    public init(name: String? = nil, bold: Bool = true) {
        self.name = name
        self.bold = bold
    }

    public static let system = OverlayFont()

    /// Шрифт размера `size` пт. Незнакомое имя (шрифт удалили) — системный.
    public func ctFont(size: Double) -> CTFont {
        let base: CTFont
        if let name, let named = Self.installed(name, size: size) {
            base = named
        } else {
            base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        guard bold else {
            return base
        }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base
    }

    /// PostScript-имена установленных семейств (по одному начертанию на семейство, по алфавиту) для выбора в окне.
    public static func available() -> [(name: String, family: String)] {
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = (CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor]) ?? []
        var families: [String: String] = [:]
        for descriptor in descriptors {
            guard let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String,
                  !family.hasPrefix("."),
                  let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else {
                continue
            }
            let style = CTFontDescriptorCopyAttribute(descriptor, kCTFontStyleNameAttribute) as? String
            if families[family] == nil || style == "Regular" {
                families[family] = name
            }
        }
        return families.map { (name: $0.value, family: $0.key) }.sorted { $0.family < $1.family }
    }
}

/// Строка текста Core Text: ширина и рисование.
public enum OverlayText {
    public static func line(_ text: String, font: CTFont, color: OverlayColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// Ширина строки, пт.
    public static func width(_ text: String, font: CTFont) -> Double {
        CTLineGetTypographicBounds(line(text, font: font, color: .white), nil, nil, nil)
    }
}

// MARK: - Private

private func clamped(_ value: Double) -> Double {
    min(max(value, 0), 1)
}

private extension OverlayFont {
    static func installed(_ name: String, size: Double) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        // Незнакомое имя Core Text молча заменяет запасным шрифтом: проверяем, что получили то, что просили.
        return CTFontCopyPostScriptName(font) as String == name ? font : nil
    }
}
