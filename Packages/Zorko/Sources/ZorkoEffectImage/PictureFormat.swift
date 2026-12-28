import Foundation
import ZorkoEffects

/// Общее у форматов из одной картинки: те же файлы и та же проверка, разный смысл.
protocol PictureFormat: EffectFormat {
    func content(_ picture: Picture) -> any EffectContent
}

extension PictureFormat {
    static var role: String { "image" }

    public var version: Int { 1 }
    public var importTypes: [String] { Picture.fileTypes }

    public func resources(from file: EffectFile) throws -> [String: EffectFile] {
        [Self.role: EffectFile(name: "image.\(file.type)", data: file.data)]
    }

    public func load(_ resources: [String: Data]) throws -> any EffectContent {
        guard let data = resources[Self.role] else {
            throw EffectError.missingFile("image")
        }
        return content(try Picture(data))
    }

    func sample(_ sample: PictureSample) -> EffectSample {
        EffectSample(id: "\(id).\(sample.rawValue)", title: sample.title, format: id) {
            EffectFile(name: "\(sample.title).png", data: sample.png())
        }
    }
}

/// Содержимое с картинкой: об уменьшении говорится одинаково.
protocol PictureContent: EffectContent {
    var picture: Picture { get }
}

extension PictureContent {
    var notices: [String] {
        guard let original = picture.reducedFrom else {
            return []
        }
        return ["Картинка \(Int(original.width))×\(Int(original.height)) уменьшена до "
            + "\(Int(picture.size.width))×\(Int(picture.size.height))"]
    }
}
