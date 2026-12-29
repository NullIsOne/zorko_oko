/// Встроенные примеры наборов. Они же — примеры схемы JSON.
enum FilterChainSample: String, CaseIterable {
    case oldFilm
    case comic
    case pixels

    var title: String {
        switch self {
        case .oldFilm: "Старое кино"
        case .comic: "Комикс"
        case .pixels: "Пиксели"
        }
    }

    var json: String {
        switch self {
        case .oldFilm:
            """
            {
              "version": 1,
              "filters": [
                { "filter": "CISepiaTone", "parameters": { "intensity": 0.7 } },
                { "filter": "CIColorControls", "parameters": { "saturation": 0.8, "contrast": 1.1 } },
                { "filter": "CIBloom", "parameters": { "radius": 12, "intensity": 0.3 } },
                { "filter": "CIVignette", "parameters": { "intensity": 0.8, "radius": 1.6 } }
              ]
            }
            """
        case .comic:
            """
            {
              "version": 1,
              "filters": [
                { "filter": "CIComicEffect" },
                { "filter": "CIVibrance", "parameters": { "amount": 0.6 } }
              ]
            }
            """
        case .pixels:
            """
            {
              "version": 1,
              "filters": [
                { "filter": "CIPixellate", "parameters": { "scale": 18, "center": [0.5, 0.5] } },
                { "filter": "CIColorPosterize", "parameters": { "levels": 8 } }
              ]
            }
            """
        }
    }
}
