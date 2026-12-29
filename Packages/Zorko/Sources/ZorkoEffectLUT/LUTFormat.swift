import Foundation
import ZorkoEffects

/// Формат «LUT»: цветокоррекция по таблице `.cube` с ползунком силы.
public struct LUTFormat: EffectFormat {
    static let strength = EffectParameter(id: "strength", title: "Сила", range: 0 ... 1, defaultValue: 1)
    static let role = "lut"

    public let id = "lut.cube"
    public let version = 1
    public let title = "LUT"
    public let importTypes = ["cube"]

    public init() {}

    public var parameters: [EffectParameter] { [Self.strength] }

    public var samples: [EffectSample] {
        LUTSample.allCases.map { sample in
            EffectSample(id: "\(id).\(sample.rawValue)", title: sample.title) {
                EffectFile(name: "\(sample.title).cube", data: sample.file().text(title: sample.title))
            }
        }
    }

    public func resources(from file: EffectFile) throws -> [String: EffectFile] {
        [Self.role: EffectFile(name: "lut.cube", data: file.data)]
    }

    public func load(_ resources: [String: Data]) throws -> any EffectContent {
        guard let data = resources[Self.role] else {
            throw EffectError.missingFile("lut.cube")
        }
        return LUTContent(cube: try CubeFile(parsing: data).cube())
    }
}

/// Загруженная таблица: сила меняет только готовый куб, файл заново не читается.
struct LUTContent: EffectContent {
    let cube: ColorCube

    func stage(parameters: [String: Double]) -> any EffectStage {
        LUTStage(dimension: cube.dimension, data: cube.data(strength: LUTFormat.strength.value(in: parameters)))
    }
}
