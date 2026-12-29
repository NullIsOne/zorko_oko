import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoProcessing
import ZorkoTestSupport
@testable import ZorkoApp

/// Формат, которому нужна глубина.
private struct DepthFormat: EffectFormat {
    struct Content: EffectContent {
        let capabilities: EffectCapabilities = .depth

        func stage(parameters _: [String: Double]) -> any EffectStage {
            BlankFormat.Content()
        }
    }

    let id = "test.depth"
    let version = 1
    let title = "По глубине"
    let importTypes = ["depth"]

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["depth": file]
    }

    func load(_: [String: Data]) throws -> any EffectContent {
        Content()
    }
}

private final class CardCapture: FrameCapturing {
    var frame = CapturedFrame.testCard()

    func captureFrame() async -> CapturedFrame? {
        frame
    }
}

@MainActor
private extension EffectsFixture {
    func customEffects(_ library: EffectLibrary, capture: CardCapture = CardCapture()) -> CustomEffectsViewModel {
        CustomEffectsViewModel(library: library, effects: effects,
                               output: OutputController(pipeline: FramePipeline(sink: FakeFrameSink()), settings: store),
                               capture: capture)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct CustomEffectsViewModelTests {
    /// Эффекту нужна глубина: на вебке — причина и кадр без него, на Kinect — работает и включает глубину.
    @Test func depthEffectDependsOnSource() async throws {
        let fixture = EffectsFixture()
        let library = EffectLibrary(settings: fixture.store, registry: EffectFormatRegistry([DepthFormat()]),
                                    directory: fixture.directory) { [effects = fixture.effects] in effects.customEffects = $0 }
        let viewModel = fixture.customEffects(library)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString).depth")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        await library.open([file])
        #expect(viewModel.pendingProblem(try #require(viewModel.pending))?.contains("Kinect") == true)
        await library.confirmImport()
        let item = try #require(viewModel.items.first)
        #expect(viewModel.problem(item)?.contains("Kinect") == true)
        #expect(!fixture.target.effectsConfiguration.isActive)

        fixture.effects.sourceChanged(hasDepth: true, isInfrared: false)
        #expect(viewModel.problem(item) == nil)
        #expect(fixture.target.effectsConfiguration.isActive)
        #expect(fixture.kinect.depthEnabled)
    }

    /// Перетаскивание и «Выше / Ниже»; чужой текст, брошенный на строку, не принимается.
    @Test func reordering() async throws {
        let fixture = EffectsFixture()
        let library = EffectLibrary(settings: fixture.store, registry: EffectFormatRegistry([BlankFormat()]),
                                    directory: fixture.directory) { _ in }
        let viewModel = fixture.customEffects(library)
        for name in ["a", "b", "c"] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).blank")
            try Data("x".utf8).write(to: file)
            await library.open([file])
            library.renamePending(name)
            await library.confirmImport()
            try FileManager.default.removeItem(at: file)
        }
        func names() -> [String] { viewModel.items.map(\.effect.name) }
        #expect(viewModel.move(viewModel.items[2].id.uuidString, onto: viewModel.items[0]))
        #expect(names() == ["c", "a", "b"])
        viewModel.move(viewModel.items[0], offset: 1)
        #expect(names() == ["a", "c", "b"])
        #expect(viewModel.neighbour(of: viewModel.items[0], offset: -1) == nil)
        #expect(!viewModel.move("просто текст", onto: viewModel.items[0]))
        #expect(!viewModel.move(UUID().uuidString, onto: viewModel.items[0]))
    }

    /// «Кадр-образец» сохраняется в выбранную папку; кадров нет — понятное сообщение.
    @Test func savesSample() async throws {
        let fixture = EffectsFixture()
        let capture = CardCapture()
        let library = EffectLibrary(settings: fixture.store, registry: EffectFormatRegistry(), directory: fixture.directory) { _ in }
        let viewModel = fixture.customEffects(library, capture: capture)
        await viewModel.saveSample(to: fixture.directory)
        #expect(viewModel.sampleMessage?.contains("кадр, маска)") == true)
        let saved = try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil)
        #expect(saved.count == 1)
        capture.frame = nil
        await viewModel.saveSample(to: fixture.directory)
        #expect(viewModel.sampleMessage == "Камера не даёт кадров")
    }
}
