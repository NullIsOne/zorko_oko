import CoreImage

/// Параметр фильтра в наборе. В JSON имя — как у Apple, без приставки `input`: `inputRadius` → `radius`.
struct FilterParameter: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case number(ClosedRange<Double>)
        /// Длина в точках кадра высотой 1080: на любом разрешении вид один. Второе — значение по умолчанию.
        case length(ClosedRange<Double>, Double)
        /// Угол в градусах.
        case angle(ClosedRange<Double>)
        /// Точка [x, y] в долях видимого кадра от левого нижнего угла; по умолчанию — центр.
        case point
        /// Цвет [r, g, b], 0…1.
        case color
    }

    let name: String
    let kind: Kind

    init(_ name: String, _ kind: Kind) {
        self.name = name
        self.kind = kind
    }

    /// Ключ Core Image.
    var key: String { "input" + name.prefix(1).uppercased() + name.dropFirst() }
}

/// Разрешённый фильтр. Чего нет в списке — отказ: сюда не попадают фильтры, которым нужны вторая картинка, свой код
/// или файлы, и те, что меняют размер кадра.
struct FilterKind: Equatable, Sendable {
    let name: String
    let parameters: [FilterParameter]
    /// Фильтр смотрит на соседние точки: край кадра продолжается наружу, чтобы не темнел.
    let usesNeighbours: Bool

    static let all: [String: FilterKind] = Dictionary(uniqueKeysWithValues: (colors + neighbours).map { ($0.name, $0) })
}

// MARK: - Private

private extension FilterKind {
    static let zeroToOne = FilterParameter.Kind.number(0 ... 1)
    static let signed = FilterParameter.Kind.number(-1 ... 1)
    static let halfTurn = FilterParameter.Kind.angle(-180 ... 180)

    /// Меняют только цвет точки (виньетки — ещё по месту в кадре).
    static let colors: [FilterKind] = [
        color("CIColorControls", ("saturation", .number(0 ... 2)), ("brightness", signed), ("contrast", .number(0.25 ... 4))),
        color("CIExposureAdjust", ("EV", .number(-5 ... 5))),
        color("CIGammaAdjust", ("power", .number(0.25 ... 4))),
        color("CIHueAdjust", ("angle", halfTurn)),
        color("CIVibrance", ("amount", signed)),
        color("CISepiaTone", ("intensity", zeroToOne)),
        color("CIColorMonochrome", ("color", .color), ("intensity", zeroToOne)),
        color("CIFalseColor", ("color0", .color), ("color1", .color)),
        color("CIColorInvert"),
        color("CIColorPosterize", ("levels", .number(2 ... 30))),
        color("CIPhotoEffectChrome"), color("CIPhotoEffectFade"), color("CIPhotoEffectInstant"), color("CIPhotoEffectMono"),
        color("CIPhotoEffectNoir"), color("CIPhotoEffectProcess"), color("CIPhotoEffectTonal"), color("CIPhotoEffectTransfer"),
        color("CIThermal"),
        color("CIXRay"),
        color("CIDither", ("intensity", zeroToOne)),
        color("CIVignette", ("intensity", signed), ("radius", .number(0 ... 2))),
        color("CIVignetteEffect", ("center", .point), ("radius", .length(0 ... 2000, 700)), ("intensity", signed),
              ("falloff", zeroToOne)),
    ]

    /// Смотрят на соседние точки.
    static let neighbours: [FilterKind] = [
        spatial("CIHighlightShadowAdjust", ("highlightAmount", zeroToOne), ("shadowAmount", signed),
                ("radius", .length(0 ... 20, 0))),
        spatial("CIGaussianBlur", ("radius", .length(0 ... 100, 10))),
        spatial("CIBoxBlur", ("radius", .length(1 ... 100, 10))),
        spatial("CIMotionBlur", ("radius", .length(0 ... 100, 20)), ("angle", halfTurn)),
        spatial("CIZoomBlur", ("center", .point), ("amount", .length(-100 ... 100, 20))),
        spatial("CIBloom", ("radius", .length(0 ... 100, 10)), ("intensity", zeroToOne)),
        spatial("CIGloom", ("radius", .length(0 ... 100, 10)), ("intensity", zeroToOne)),
        spatial("CISharpenLuminance", ("sharpness", .number(0 ... 2)), ("radius", .length(0 ... 20, 2))),
        spatial("CIUnsharpMask", ("radius", .length(0 ... 100, 3)), ("intensity", zeroToOne)),
        spatial("CINoiseReduction", ("noiseLevel", .number(0 ... 0.1)), ("sharpness", .number(0 ... 2))),
        spatial("CIMedianFilter"),
        spatial("CIPixellate", ("center", .point), ("scale", .length(2 ... 200, 16))),
        spatial("CIHexagonalPixellate", ("center", .point), ("scale", .length(2 ... 200, 16))),
        spatial("CICrystallize", ("center", .point), ("radius", .length(2 ... 100, 20))),
        spatial("CIPointillize", ("center", .point), ("radius", .length(2 ... 100, 20))),
        spatial("CIEdges", ("intensity", .number(0 ... 10))),
        spatial("CIComicEffect"),
        spatial("CIDotScreen", ("center", .point), ("angle", halfTurn), ("width", .length(2 ... 100, 12)),
                ("sharpness", zeroToOne)),
        spatial("CILineScreen", ("center", .point), ("angle", halfTurn), ("width", .length(2 ... 100, 12)),
                ("sharpness", zeroToOne)),
        spatial("CICMYKHalftone", ("center", .point), ("angle", halfTurn), ("width", .length(2 ... 100, 12)),
                ("sharpness", zeroToOne), ("GCR", zeroToOne), ("UCR", zeroToOne)),
        spatial("CIBumpDistortion", ("center", .point), ("radius", .length(0 ... 1000, 300)), ("scale", signed)),
        spatial("CIPinchDistortion", ("center", .point), ("radius", .length(0 ... 1000, 300)), ("scale", zeroToOne)),
        spatial("CITwirlDistortion", ("center", .point), ("radius", .length(0 ... 1000, 300)), ("angle", .angle(-720 ... 720))),
    ]

    static func color(_ name: String, _ parameters: (String, FilterParameter.Kind)...) -> FilterKind {
        FilterKind(name: name, parameters: parameters.map { FilterParameter($0, $1) }, usesNeighbours: false)
    }

    static func spatial(_ name: String, _ parameters: (String, FilterParameter.Kind)...) -> FilterKind {
        FilterKind(name: name, parameters: parameters.map { FilterParameter($0, $1) }, usesNeighbours: true)
    }
}
