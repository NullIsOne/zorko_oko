import Foundation
import ZorkoCore
import ZorkoEffectImage
import ZorkoEffects

/// Аватар из картинок: zip с `avatar.json` и слоями персонажа. Мимику и место лица даёт общий слой аватара.
public struct SpriteAvatarFormat: AvatarFormat {
    static let role = "avatar"
    /// Предел всех картинок вместе: в памяти точка занимает 4 байта, а с уменьшенными копиями — ещё на треть больше.
    static let maximumPixels = 32_000_000

    public let id = "avatar.sprites"
    public let version = 1
    public let title = "Аватар из картинок"
    public let importTypes = ["zip"]
    public let resourceTypes = ["json", "png"]

    public init() {}

    public var samples: [EffectSample] {
        [EffectSample(id: "\(id).cat", title: "Кот", format: id) {
            EffectFile(name: "Кот.zip", data: CatSample.archive())
        }]
    }

    /// Роль картинки — её имя из `avatar.json`. Лишние файлы архива не берутся.
    public func resources(from file: EffectFile) throws -> [String: EffectFile] {
        let entries = try ZipArchive.read(file.data, limit: EffectPackage.maximumSize)
        // Finder кладёт в архив папку целиком: картинки ищем рядом с описанием.
        guard let found = entries.filter({ ($0.path as NSString).lastPathComponent == AvatarDescription.fileName })
            .min(by: { $0.path.count < $1.path.count }) else {
            throw EffectError.missingFile(AvatarDescription.fileName)
        }
        let folder = String(found.path.dropLast(AvatarDescription.fileName.count))
        var resources = [Self.role: EffectFile(name: AvatarDescription.fileName, data: found.data)]
        for name in try AvatarDescription(parsing: found.data).imageNames {
            guard let entry = entries.first(where: { $0.path == folder + name }) else {
                throw EffectError.missingFile(name)
            }
            let image = EffectFile(name: name, data: entry.data)
            guard image.type == "png" else {
                throw EffectError.invalidContent("Картинки аватара — PNG, а внутри «\(name)»")
            }
            resources[name] = image
        }
        return resources
    }

    public func makeRenderer(_ resources: [String: Data]) throws -> any AvatarRenderer {
        guard let data = resources[Self.role] else {
            throw EffectError.missingFile(AvatarDescription.fileName)
        }
        let description = try AvatarDescription(parsing: data)
        var pictures: [String: Picture] = [:], pixels = 0.0
        for name in description.imageNames.sorted() {
            guard let data = resources[name] else {
                throw EffectError.missingFile(name)
            }
            let picture: Picture
            do {
                picture = try Picture(data)
            } catch {
                throw EffectError.invalidContent("«\(name)»: \(error.localizedDescription)")
            }
            pixels += picture.size.width * picture.size.height
            guard pixels <= Double(Self.maximumPixels) else {
                throw EffectError.invalidContent("Картинки аватара слишком большие: вместе можно до "
                    + "\(Self.maximumPixels / 1_000_000) мегапикселей")
            }
            pictures[name] = picture
        }
        return SpriteAvatarRenderer(description, pictures: pictures)
    }
}
