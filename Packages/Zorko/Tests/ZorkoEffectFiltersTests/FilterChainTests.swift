import CoreImage
import Foundation
import Testing
import ZorkoEffects
@testable import ZorkoEffectFilters

@Suite struct FilterChainTests {
    func parse(_ text: String) throws -> FilterChain {
        try FilterChain(parsing: Data(text.utf8))
    }

    @Test func parsesChain() throws {
        let chain = try parse(#"""
        { "filters": [
          { "filter": "CIGaussianBlur", "parameters": { "radius": 4 } },
          { "filter": "CIFalseColor", "parameters": { "color0": [0, 0, 0.5], "color1": [1, 1, 0] } },
          { "filter": "CIColorInvert" }
        ] }
        """#)
        #expect(chain.steps.map(\.kind.name) == ["CIGaussianBlur", "CIFalseColor", "CIColorInvert"])
        #expect(chain.steps[0].values == ["radius": .number(4)])
        #expect(chain.steps[1].values["color0"] == .numbers([0, 0, 0.5]))
    }

    @Test(arguments: [
        ("не JSON", "это не JSON"),
        ("[]", "набор — это объект"),
        ("{}", "нужен список «filters»"),
        (#"{"filters": []}"#, "нужен список «filters»"),
        (#"{"filters": [1]}"#, "фильтр 1 — это объект"),
        (#"{"filters": [{}]}"#, "фильтр 1: нет имени"),
        (#"{"version": 2, "filters": [{"filter": "CIColorInvert"}]}"#, "набор новее"),
        (#"{"version": 0.5, "filters": [{"filter": "CIColorInvert"}]}"#, "неверная версия"),
        (#"{"filter": [], "filters": []}"#, "неизвестное поле «filter»"),
        (#"{"filters": [{"filter": "CIColorInvert", "params": {}}]}"#, "неизвестное поле «params»"),
        // Свой код, вторая картинка и генераторы не разрешены.
        (#"{"filters": [{"filter": "CIColorKernel"}]}"#, "фильтр «CIColorKernel» не разрешён"),
        (#"{"filters": [{"filter": "CIBlendWithMask"}]}"#, "фильтр «CIBlendWithMask» не разрешён"),
        (#"{"filters": [{"filter": "CICheckerboardGenerator"}]}"#, "не разрешён"),
        (#"{"filters": [{"filter": "CIGaussianBlur", "parameters": {"radius": 500}}]}"#,
         "CIGaussianBlur: «radius» — от 0 до 100, а в файле 500"),
        (#"{"filters": [{"filter": "CIGaussianBlur", "parameters": {"radius": "4"}}]}"#, "«radius» — это число"),
        (#"{"filters": [{"filter": "CIGaussianBlur", "parameters": {"radius": true}}]}"#, "«radius» — это число"),
        (#"{"filters": [{"filter": "CIGaussianBlur", "parameters": {"inputImage": 1}}]}"#, "неизвестный параметр «inputImage»"),
        (#"{"filters": [{"filter": "CIPixellate", "parameters": {"center": [0.5]}}]}"#, "«center» — это [x, y]"),
        (#"{"filters": [{"filter": "CIPixellate", "parameters": {"center": [0.5, 100]}}]}"#, "«center» — это [x, y]"),
        (#"{"filters": [{"filter": "CIFalseColor", "parameters": {"color0": "red"}}]}"#, "«color0» — это [r, g, b]"),
    ])
    func rejectsWithReason(text: String, reason: String) {
        let error = #expect(throws: EffectError.self) {
            try parse(text)
        }
        #expect(error?.localizedDescription.contains(reason) == true, "\(error?.localizedDescription ?? "")")
    }

    @Test func limits() {
        let filters = Array(repeating: #"{"filter": "CIColorInvert"}"#, count: FilterChain.maximumSteps + 1).joined(separator: ",")
        #expect(throws: EffectError.invalidContent("Набор Core Image: фильтров 13, можно до 12")) {
            try parse("{\"filters\": [\(filters)]}")
        }
        #expect(throws: EffectError.invalidContent("Набор Core Image: файл больше 64 КБ")) {
            try parse(String(repeating: " ", count: FilterChain.maximumBytes + 1))
        }
    }

    /// Каталог совпадает с системой: фильтр есть, параметры называются так же, лишних обязательных входов нет.
    @Test func catalogMatchesCoreImage() throws {
        #expect(FilterKind.all.count > 40)
        for kind in FilterKind.all.values.sorted(by: { $0.name < $1.name }) {
            let filter = try #require(CIFilter(name: kind.name), "\(kind.name)")
            #expect(filter.inputKeys.contains(kCIInputImageKey), "\(kind.name)")
            for parameter in kind.parameters {
                #expect(filter.inputKeys.contains(parameter.key), "\(kind.name).\(parameter.key)")
                let type = (filter.attributes[parameter.key] as? [String: Any])?[kCIAttributeClass] as? String
                let expected = switch parameter.kind {
                case .point: "CIVector"
                case .color: "CIColor"
                default: "NSNumber"
                }
                #expect(type == expected, "\(kind.name).\(parameter.key)")
                if case .length(let range, let standard) = parameter.kind {
                    #expect(range.contains(standard), "\(kind.name).\(parameter.key)")
                }
            }
        }
    }

    /// Документ называет ровно те фильтры, что разрешены.
    @Test func documentationListsCatalog() throws {
        let root = URL(fileURLWithPath: #filePath).pathComponents.dropLast(5)
        let url = URL(fileURLWithPath: NSString.path(withComponents: Array(root) + ["docs", "effects-format.md"]))
        let text = try String(contentsOf: url, encoding: .utf8)
        let rows = text.split(separator: "\n").filter { $0.hasPrefix("| `CI") }
        let names = rows.compactMap { $0.split(separator: "`").dropFirst().first.map(String.init) }
        #expect(Set(names) == Set(FilterKind.all.keys))
        for row in rows {
            let parts = row.split(separator: "`").map(String.init)
            let kind = try #require(FilterKind.all[parts[1]])
            for parameter in kind.parameters {
                #expect(row.contains("`\(parameter.name)`"), "\(kind.name).\(parameter.name)")
            }
        }
    }
}
