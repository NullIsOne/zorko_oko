import CoreImage
import Foundation
import ZorkoEffects

/// Формат «Набор Core Image»: цепочка встроенных фильтров из JSON с ползунком силы. Своего кода в наборе нет.
public struct FilterChainFormat: EffectFormat {
    static let strength = EffectParameter(id: "strength", title: "Сила", range: 0 ... 1, defaultValue: 1)
    static let role = "chain"

    public let id = "coreimage.chain"
    public let version = 1
    public let title = "Набор Core Image"
    public let importTypes = ["json"]

    public init() {}

    public var parameters: [EffectParameter] { [Self.strength] }

    public var samples: [EffectSample] {
        FilterChainSample.allCases.map { sample in
            EffectSample(id: "\(id).\(sample.rawValue)", title: sample.title, format: id) {
                EffectFile(name: "\(sample.title).json", data: Data(sample.json.utf8))
            }
        }
    }

    public func resources(from file: EffectFile) throws -> [String: EffectFile] {
        [Self.role: EffectFile(name: "chain.json", data: file.data)]
    }

    public func load(_ resources: [String: Data]) throws -> any EffectContent {
        guard let data = resources[Self.role] else {
            throw EffectError.missingFile("chain.json")
        }
        return FilterChainContent(chain: try FilterChain(parsing: data))
    }
}

struct FilterChainContent: EffectContent {
    let chain: FilterChain

    func stage(parameters: [String: Double]) -> any EffectStage {
        FilterChainStage(steps: chain.steps, strength: FilterChainFormat.strength.value(in: parameters))
    }
}

struct FilterChainStage: EffectStage {
    /// Высота кадра, в точках которого заданы длины.
    static let referenceHeight = 1080.0

    let steps: [FilterChain.Step]
    let strength: Double

    func apply(to frame: EffectFrame) -> CIImage {
        guard strength > 0 else {
            return frame.image
        }
        let extent = frame.image.extent
        let filtered = steps.reduce(frame.image) { apply($1, to: $0, visible: frame.visible).cropped(to: extent) }
            // Фильтры вроде `CIEdges` трогают и прозрачность, а кадр всегда непрозрачный.
            .composited(over: CIImage(color: .black).cropped(to: extent))
        guard strength < 1 else {
            return filtered
        }
        return frame.image.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: filtered, kCIInputTimeKey: strength,
        ]).cropped(to: extent)
    }
}

// MARK: - Private

private extension FilterChainStage {
    func apply(_ step: FilterChain.Step, to image: CIImage, visible: CGRect) -> CIImage {
        guard let filter = CIFilter(name: step.kind.name) else {
            return image
        }
        filter.setDefaults()
        filter.setValue(step.kind.usesNeighbours ? image.clampedToExtent() : image, forKey: kCIInputImageKey)
        for parameter in step.kind.parameters {
            if let value = Self.value(step.values[parameter.name], of: parameter.kind, visible: visible) {
                filter.setValue(value, forKey: parameter.key)
            }
        }
        return filter.outputImage ?? image
    }

    /// Значение для Core Image; nil — оставить значение фильтра по умолчанию.
    static func value(_ value: FilterChain.Value?, of kind: FilterParameter.Kind, visible: CGRect) -> Any? {
        switch (kind, value) {
        case (.number, .number(let number)):
            return number
        case (.angle, .number(let degrees)):
            return degrees * .pi / 180
        case (.length(let range, let standard), let value):
            var length = standard
            if case .number(let number) = value {
                length = number
            }
            // Где ноль недопустим (клетка, ширина линии), Core Image нужна хотя бы одна точка.
            return max(length * visible.height / referenceHeight, range.lowerBound > 0 ? 1 : -.infinity)
        case (.point, let value):
            var place = [0.5, 0.5]
            if case .numbers(let numbers) = value {
                place = numbers
            }
            return CIVector(x: visible.minX + visible.width * place[0], y: visible.minY + visible.height * place[1])
        case (.color, .numbers(let rgb)):
            return CIColor(red: rgb[0], green: rgb[1], blue: rgb[2])
        default:
            return nil
        }
    }
}
