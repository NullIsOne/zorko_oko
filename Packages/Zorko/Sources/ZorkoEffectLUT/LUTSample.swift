import Foundation

/// Встроенные примеры LUT. Посчитаны формулой, чужих таблиц в репозитории нет.
enum LUTSample: String, CaseIterable {
    case warmEvening
    case coldMorning
    case blackAndWhite

    static let size = 33

    var title: String {
        switch self {
        case .warmEvening: "Тёплый вечер"
        case .coldMorning: "Холодное утро"
        case .blackAndWhite: "Чёрно-белая плёнка"
        }
    }

    func file() -> CubeFile {
        let last = Float(Self.size - 1)
        return CubeFile(kind: .cube, size: Self.size, values: ColorCube.nodes(Self.size) { red, green, blue in
            color(Float(red) / last, Float(green) / last, Float(blue) / last)
        })
    }
}

// MARK: - Private

private extension LUTSample {
    func color(_ red: Float, _ green: Float, _ blue: Float) -> (Float, Float, Float) {
        switch self {
        case .warmEvening:
            // Мягкий контраст, янтарные света, чуть приподнятые тени.
            return (Self.lifted(Self.contrast(red, 0.25), 0.03) * 1.04,
                    Self.lifted(Self.contrast(green, 0.25), 0.02),
                    Self.lifted(Self.contrast(blue, 0.25), 0.04) * 0.84)
        case .coldMorning:
            // Приглушённый цвет, синева в тенях.
            let gray = Self.luminance(red, green, blue)
            let muted = [red, green, blue].map { gray + ($0 - gray) * 0.8 }
            return (muted[0] * 0.92, muted[1] * 0.98 + 0.01, Self.lifted(muted[2], 0.06))
        case .blackAndWhite:
            // Плотный контраст и едва тёплый тон бумаги.
            let gray = Self.lifted(Self.contrast(Self.luminance(red, green, blue), 0.6), 0.03)
            return (gray, gray * 0.985, gray * 0.95)
        }
    }

    static func luminance(_ red: Float, _ green: Float, _ blue: Float) -> Float {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// S-образная кривая; `amount` 0…1.
    static func contrast(_ value: Float, _ amount: Float) -> Float {
        let curve = value * value * (3 - 2 * value)
        return value + (curve - value) * amount
    }

    /// Поднять чёрное до `black`, белое не трогать.
    static func lifted(_ value: Float, _ black: Float) -> Float {
        black + value * (1 - black)
    }
}
