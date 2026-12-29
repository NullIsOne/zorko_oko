import CoreGraphics
import Foundation
import ZorkoEffects

/// `avatar.json`: из каких картинок собран персонаж и как они двигаются. Точки холста — от левого верхнего угла,
/// как в графических редакторах. «Левый» и «правый» — стороны картинки.
struct AvatarDescription: Codable, Equatable {
    /// Что выбирает картинку слоя.
    enum Driver: String, Codable {
        case mouth
        case leftEye
        case rightEye
    }

    /// За чем движется слой.
    enum Attachment: String, Codable {
        /// За лицом: место, размер, наклон и поворот.
        case head
        /// Стоит под головой и плавно идёт за шеей, но не наклоняется и не поворачивается.
        case body
    }

    struct Layer: Codable, Equatable {
        /// Одна картинка, если слой не меняется.
        var image: String?
        /// Картинки от закрытого к открытому; null — ничего не рисовать.
        var frames: [String?]?
        var driver: Driver?
        /// Середина слоя на холсте.
        var at: [Double]
        /// Размер на холсте; нет — размер картинки.
        var size: [Double]?
        /// Сдвиг при взгляде до упора вправо и вверх, в точках холста.
        var gaze: [Double]?
        /// Подъём вместе с бровями.
        var brow: Double?
        /// Насколько слой ближе к зрителю: сдвиг при повороте головы на 90°. Меньше нуля — позади головы.
        var depth: Double?
        /// Нет — голова.
        var attach: Attachment?

        /// Картинки по порядку.
        var images: [String?] { frames ?? [image] }
    }

    static let fileName = "avatar.json"
    static let maximumLayers = 32
    static let maximumFrames = 8
    static let maximumBytes = 64 << 10
    static let canvasRange = 16.0 ... 8192
    static let tiltRange = 0.0 ... 1
    static let maxTiltRange = 1.0 ... 90

    var version: Int
    var canvas: [Double]
    /// Прямоугольник лица на холсте (x, y, ширина, высота): от бровей до подбородка. Он ложится на лицо в кадре.
    var face: [Double]
    /// Шея на холсте: здесь голова соединяется с телом и вокруг этой точки наклоняется. Нет — чуть ниже подбородка.
    var neck: [Double]?
    /// Какую долю настоящего наклона головы показывать, 0…1. Нет — у персонажа с телом ослабленный, у головы без тела
    /// как есть.
    var tilt: Double?
    /// Предел наклона в градусах: чем ближе к нему, тем слабее голова наклоняется дальше.
    var maxTilt: Double?
    /// Снизу вверх.
    var layers: [Layer]

    init(version: Int = 1, canvas: [Double], face: [Double], neck: [Double]? = nil, tilt: Double? = nil, maxTilt: Double? = nil,
         layers: [Layer]) {
        self.version = version
        self.canvas = canvas
        self.face = face
        self.neck = neck
        self.tilt = tilt
        self.maxTilt = maxTilt
        self.layers = layers
    }

    init(parsing data: Data) throws {
        guard data.count <= Self.maximumBytes else {
            throw EffectError.invalidContent("avatar.json больше \(Self.maximumBytes >> 10) КБ")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EffectError.invalidContent("avatar.json — это не JSON с описанием персонажа")
        }
        try Self.checkKeys(object)
        do {
            self = try JSONDecoder().decode(AvatarDescription.self, from: data)
        } catch let error as DecodingError {
            throw EffectError.invalidContent("avatar.json: \(Self.reason(error))")
        }
        try check()
    }

    /// Имена картинок без повторов.
    var imageNames: Set<String> { Set(layers.flatMap(\.images).compactMap { $0 }) }
}

// MARK: - Private

private extension AvatarDescription {
    static let keys: Set = ["version", "canvas", "face", "neck", "tilt", "maxTilt", "layers"]
    static let layerKeys: Set = ["image", "frames", "driver", "at", "size", "gaze", "brow", "depth", "attach"]

    /// Опечатка в имени поля иначе прошла бы молча.
    static func checkKeys(_ object: [String: Any]) throws {
        let layers = object["layers"] as? [[String: Any]] ?? []
        let unknown = Set(object.keys).subtracting(keys).union(layers.flatMap { Set($0.keys).subtracting(layerKeys) })
        if let name = unknown.min() {
            throw EffectError.invalidContent("avatar.json: незнакомое поле «\(name)»")
        }
    }

    static func reason(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context, _ last: String? = nil) -> String {
            (context.codingPath.map { $0.intValue.map { String($0 + 1) } ?? $0.stringValue } + [last].compactMap { $0 })
                .joined(separator: ".")
        }
        return switch error {
        case .keyNotFound(let key, let context): "нет поля «\(path(context, key.stringValue))»"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            "неверное значение «\(path(context))»"
        @unknown default: "не читается"
        }
    }

    func check() throws {
        guard version == 1 else {
            throw version > 1 ? EffectError.newerVersion : EffectError.invalidContent("avatar.json: версия — 1")
        }
        guard canvas.count == 2, canvas.allSatisfy(Self.canvasRange.contains) else {
            throw EffectError.invalidContent("avatar.json: canvas — ширина и высота от 16 до 8192")
        }
        guard face.count == 4, face.allSatisfy(\.isFinite), face[2] >= 1, face[3] >= 1, face[0] >= 0, face[1] >= 0,
              face[0] + face[2] <= canvas[0], face[1] + face[3] <= canvas[1] else {
            throw EffectError.invalidContent("avatar.json: face — x, y, ширина и высота лица внутри холста")
        }
        guard neck.map({ $0.count == 2 && $0.allSatisfy { abs($0) <= Self.canvasRange.upperBound } }) ?? true else {
            throw EffectError.invalidContent("avatar.json: neck — два числа, основание шеи на холсте")
        }
        guard tilt.map(Self.tiltRange.contains) ?? true else {
            throw EffectError.invalidContent("avatar.json: tilt — доля наклона головы от 0 до 1")
        }
        guard maxTilt.map(Self.maxTiltRange.contains) ?? true else {
            throw EffectError.invalidContent("avatar.json: maxTilt — предел наклона головы от 1 до 90 градусов")
        }
        guard (1 ... Self.maximumLayers).contains(layers.count) else {
            throw EffectError.invalidContent("avatar.json: слоёв — от 1 до \(Self.maximumLayers)")
        }
        for (index, layer) in layers.enumerated() {
            if let problem = problem(of: layer) {
                throw EffectError.invalidContent("avatar.json, слой \(index + 1): \(problem)")
            }
        }
        guard !imageNames.isEmpty else {
            throw EffectError.invalidContent("avatar.json: нет ни одной картинки")
        }
    }

    func problem(of layer: Layer) -> String? {
        let limit = Self.canvasRange.upperBound
        func isPoint(_ values: [Double]?) -> Bool {
            values.map { $0.count == 2 && $0.allSatisfy { abs($0) <= limit } } ?? true
        }
        if (layer.image == nil) == (layer.frames == nil) {
            return "нужно одно из двух: image или frames"
        }
        if let frames = layer.frames, !(2 ... Self.maximumFrames).contains(frames.count) || layer.driver == nil {
            return "frames — от 2 до \(Self.maximumFrames) картинок и driver: mouth, leftEye или rightEye"
        }
        if layer.image != nil, layer.driver != nil {
            return "driver выбирает картинку из frames, а здесь одна image"
        }
        if !isPoint(layer.at) || !isPoint(layer.gaze) {
            return "at и gaze — два числа"
        }
        if !isPoint(layer.size) || layer.size?.contains(where: { $0 < 1 }) == true {
            return "size — ширина и высота от 1"
        }
        if abs(layer.brow ?? 0) > limit || abs(layer.depth ?? 0) > limit {
            return "brow и depth — не больше \(Int(limit))"
        }
        if layer.attach == .body, layer.gaze != nil || layer.brow != nil || layer.depth != nil {
            return "gaze, brow и depth двигают слой вместе с головой, а у этого attach — body"
        }
        return layer.images.compactMap { $0 }.first { !EffectPackage.isSafe($0) }.map { "небезопасный путь «\($0)»" }
    }
}
