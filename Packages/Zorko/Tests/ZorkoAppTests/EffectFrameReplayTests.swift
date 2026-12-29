import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoProcessing
import ZorkoShaderCompiler
@testable import ZorkoApp

/// Прогон эффектов по «Кадрам-образцам» — только если путь к ним задан
/// (`TEST_RUNNER_ZORKO_EFFECT_FRAMES=/путь/папка xcodebuild … test`): в кадрах лицо, в репозиторий они не попадают.
@Suite(.serialized) struct EffectFrameReplayTests {
    /// Папки образцов: сама заданная папка или вложенные.
    static let samples: [URL] = (ProcessInfo.processInfo.environment["ZORKO_EFFECT_FRAMES"] ?? "")
        .split(separator: ":").flatMap { path -> [URL] in
            let url = URL(fileURLWithPath: String(path))
            let nested = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            return ([url] + nested.sorted { $0.path < $1.path }).filter {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("sample.json").path)
            }
        }

    /// Каждый встроенный пример всех форматов в каждой области: рендер есть и укладывается в кадр.
    @Test(.enabled(if: !EffectFrameReplayTests.samples.isEmpty, "нужен путь к кадрам-образцам"))
    func ownerFrames() throws {
        let registry = AppContainer.effectFormats(shaders: LocalShaderCompiler())
        for url in Self.samples {
            let captured = try EffectFrameSample.load(url)
            for sample in registry.samples {
                var (package, _) = try EffectPackage.open(sample.makeFile(), registry: registry, as: sample.format)
                for area in CustomEffect.Area.allCases {
                    package.effect.area = area
                    var configuration = captured.configuration
                    configuration.customEffects = CustomEffectChain([try package.load(registry)])
                    let processor = EffectProcessor()
                    var best = Double.infinity
                    for _ in 0 ..< 10 {
                        let started = ProcessInfo.processInfo.systemUptime
                        #expect(processor.render(captured.frame, configuration: configuration, to: .hd1080) != nil)
                        best = min(best, (ProcessInfo.processInfo.systemUptime - started) * 1000)
                    }
                    print(String(format: "%@, %@, %@: %.1f мс", url.lastPathComponent, sample.title, area.title, best))
                    #expect(best < FramePipeline.EffectTimes.budget * 1000)
                }
            }
        }
    }
}
