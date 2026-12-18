import Foundation
import Testing

/// Звук отделяем от картинки: модули звука собираются без видео, Vision и Core Image, а видео — без звука.
/// SPM уже не даёт импортировать модуль без зависимости; здесь проверяем сами зависимости в Package.swift
/// и импорты системных фреймворков, которые SPM не ограничивает.
@Suite struct ModuleBoundaryTests {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let audioModules = ["ZvonkoInput", "ZvonkoInputKinect", "ZvonkoProcessing", "ZvonkoOutput", "ZvonkoKit"]
    static let videoModules = ["ZorkoInput", "ZorkoInputKinect", "ZorkoOutput", "ZorkoVision", "ZorkoProcessing"]
    /// Общие для звука и картинки: типы и одно устройство Kinect.
    static let sharedModules = ["ZorkoCore", "ZorkoKinectDevice", "CLibFreenect"]
    /// Сторонние C-библиотеки звука.
    static let audioLibraries = ["CRNNoise", "CSpeexDSP"]
    static let videoFrameworks = ["Vision", "CoreImage", "Metal", "MetalKit", "CoreMediaIO", "VideoToolbox"]

    /// Зависимости таргета из Package.swift: `.target(name: "X", dependencies: [...])`.
    static func dependencies(of target: String) throws -> [String] {
        let manifest = try String(contentsOf: packageRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let pattern = #"\.target\(\s*name:\s*"\#(target)"\s*,\s*dependencies:\s*\[([^\]]*)\]"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(manifest.startIndex..., in: manifest)
        guard let match = regex.firstMatch(in: manifest, range: range),
              let list = Range(match.range(at: 1), in: manifest)
        else {
            return []
        }
        return manifest[list].split(separator: ",").map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \n\"")).replacingOccurrences(of: "\"", with: "")
        }.filter { !$0.isEmpty }
    }

    /// Модули, которые импортируют исходники таргета.
    static func imports(of target: String) throws -> Set<String> {
        let directory = packageRoot.appendingPathComponent("Sources/\(target)")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var result = Set<String>()
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let words = line.split(separator: " ")
                if let index = words.firstIndex(of: "import"), index + 1 < words.count,
                   words[..<index].allSatisfy({ $0.hasPrefix("@") }) {
                    result.insert(String(words[index + 1]))
                }
            }
        }
        return result
    }

    @Test func manifestIsReadable() throws {
        #expect(try Self.dependencies(of: "ZvonkoKit").contains("ZvonkoInput"))
        #expect(try Self.imports(of: "ZvonkoKit").contains("ZvonkoInput"))
    }

    @Test func audioDoesNotDependOnVideo() throws {
        for module in Self.audioModules {
            let allowed = Set(Self.audioModules + Self.sharedModules + Self.audioLibraries)
            let deps = try Self.dependencies(of: module)
            #expect(deps.allSatisfy(allowed.contains), "\(module): \(deps)")
            let imports = try Self.imports(of: module)
            #expect(imports.isDisjoint(with: Self.videoModules + Self.videoFrameworks + ["ZorkoApp"]), "\(module): \(imports)")
        }
    }

    /// Модули звука одного уровня друг от друга не зависят, от них зависит только ZvonkoKit.
    @Test func audioModulesOfOneLevelAreIndependent() throws {
        let level = ["ZvonkoInput", "ZvonkoProcessing", "ZvonkoOutput"]
        for module in level {
            let deps = try Self.dependencies(of: module)
            #expect(Set(deps).isDisjoint(with: level), "\(module): \(deps)")
        }
    }

    @Test func videoDoesNotDependOnAudio() throws {
        for module in Self.videoModules {
            let deps = try Self.dependencies(of: module)
            #expect(Set(deps).isDisjoint(with: Self.audioModules + Self.audioLibraries), "\(module): \(deps)")
            let imports = try Self.imports(of: module)
            #expect(imports.isDisjoint(with: Self.audioModules), "\(module): \(imports)")
        }
    }
}
