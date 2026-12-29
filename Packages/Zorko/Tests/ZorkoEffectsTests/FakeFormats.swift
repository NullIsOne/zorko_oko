import CoreImage
import Foundation
import ZorkoCore
@testable import ZorkoEffects

/// Выдуманный формат «тон»: в файле — число, которое прибавляется к яркости. Ядро о нём не знает: всё, что нужно
/// новому формату, — этот тип и строка в реестре.
struct ToneFormat: EffectFormat {
    var id = "test.tone"
    var version = 1
    var title = "Тон"
    var importTypes = ["tone"]
    var needs: EffectCapabilities = []
    var defaultArea = CustomEffect.Area.frame
    var suggested: [String: Double] = [:]
    var notices: [String] = []

    var parameters: [EffectParameter] {
        [EffectParameter(id: "scale", title: "Сила", range: 0 ... 2, defaultValue: 1)]
    }

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["tone": EffectFile(name: "value.tone", data: file.data)]
    }

    func load(_ resources: [String: Data]) throws -> any EffectContent {
        guard let data = resources["tone"], let tone = Double(String(decoding: data, as: UTF8.self)) else {
            throw EffectError.invalidContent("в файле не число")
        }
        return ToneContent(tone: tone, capabilities: needs, notices: notices, suggestedParameters: suggested)
    }

    /// В версии 2 сила стала вдвое меньше.
    func upgrade(_ reference: CustomEffect.FormatReference) -> CustomEffect.FormatReference {
        var upgraded = reference
        upgraded.version = version
        upgraded.parameters["scale"] = reference.parameters["scale"].map { $0 / 2 }
        return upgraded
    }
}

struct ToneContent: EffectContent {
    let tone: Double
    let capabilities: EffectCapabilities
    let notices: [String]
    let suggestedParameters: [String: Double]

    func stage(parameters: [String: Double]) -> any EffectStage {
        ToneStage(tone: tone * (parameters["scale"] ?? .nan))
    }
}

struct ToneStage: EffectStage {
    let tone: Double

    func apply(to frame: EffectFrame) -> CIImage {
        let bias = CIVector(x: tone, y: tone, z: tone, w: 0)
        return frame.image.applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": bias])
    }
}

/// Формат, который удваивает яркость: с «тоном» показывает порядок цепочки.
struct DoubleFormat: EffectFormat {
    let id = "test.double"
    let version = 1
    let title = "Вдвое ярче"
    let importTypes = ["double"]

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["double": file]
    }

    func load(_: [String: Data]) throws -> any EffectContent {
        DoubleContent()
    }
}

struct DoubleContent: EffectContent, EffectStage {
    func stage(parameters _: [String: Double]) -> any EffectStage {
        self
    }

    func apply(to frame: EffectFrame) -> CIImage {
        frame.image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 2, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 2, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 2, w: 0),
        ])
    }
}

/// Аватар — белый квадрат на месте лица. `count` — сколько раз его рисовали.
struct SquareAvatarFormat: AvatarFormat {
    final class Counter: @unchecked Sendable {
        var value = 0
    }

    struct Renderer: AvatarRenderer {
        let hasBody: Bool
        let count: Counter

        func render(_ rig: AvatarRig, size: CGSize) -> CIImage? {
            count.value += 1
            let face = CGRect(x: rig.faceRect.minX * size.width, y: rig.faceRect.minY * size.height,
                              width: rig.faceRect.width * size.width, height: rig.faceRect.height * size.height)
            return CIImage(color: .white).cropped(to: face)
        }
    }

    let id = "test.avatar"
    let version = 1
    let title = "Квадрат"
    let importTypes = ["square"]
    var hasBody = false
    var count = Counter()

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["model": file]
    }

    func makeRenderer(_: [String: Data]) throws -> any AvatarRenderer {
        Renderer(hasBody: hasBody, count: count)
    }
}

/// Рендер без управления цветом, как в `EffectProcessor`.
enum Render {
    static let extent = CGRect(x: 0, y: 0, width: 16, height: 16)

    static func gray(_ value: Double) -> CIImage {
        CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: extent)
    }

    /// Маска: левая половина — человек.
    static var leftMask: CIImage {
        let person = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 16))
        return person.composited(over: CIImage(color: .black).cropped(to: extent))
    }

    /// Красный канал пикселя 0…1.
    static func red(_ image: CIImage, x: Int, y: Int) -> Double {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        var pixel: [UInt8] = [0, 0, 0, 0]
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return Double(pixel[0]) / 255
    }
}
