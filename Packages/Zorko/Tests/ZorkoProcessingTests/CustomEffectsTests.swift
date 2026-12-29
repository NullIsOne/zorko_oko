import CoreImage
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoTestSupport
@testable import ZorkoProcessing

/// Формат для тестов: заливка белым с заданными требованиями.
struct WhiteFormat: EffectFormat {
    struct Content: EffectContent, EffectStage {
        let capabilities: EffectCapabilities

        func stage(parameters _: [String: Double]) -> any EffectStage {
            self
        }

        /// Просил мимику, а её нет — кадр как есть, как у аватара.
        func apply(to frame: EffectFrame) -> CIImage {
            capabilities.contains(.avatarRig) && frame.avatarRig == nil
                ? frame.image : CIImage(color: .white).cropped(to: frame.image.extent)
        }
    }

    let id = "test.white"
    let version = 1
    let title = "Белый"
    let importTypes = ["white"]
    var needs: EffectCapabilities = []

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["white": file]
    }

    func load(_: [String: Data]) throws -> any EffectContent {
        Content(capabilities: needs)
    }

    static func effect(area: CustomEffect.Area = .frame, needs: EffectCapabilities = []) throws -> LoadedEffect {
        let registry = EffectFormatRegistry([WhiteFormat(needs: needs)])
        var package = try EffectPackage.open(EffectFile(name: "a.white", data: Data()), registry: registry).package
        package.effect.area = area
        return try package.load(registry)
    }
}

@Suite struct CustomEffectsProcessingTests {
    func configuration(_ effects: [LoadedEffect], depth: Bool = false, infrared: Bool = false,
                       change: (inout EffectSettings) -> Void = { _ in }) -> EffectsConfiguration {
        var settings = EffectSettings()
        change(&settings)
        var configuration = EffectsConfiguration(settings: settings, sourceHasDepth: depth, isInfrared: infrared)
        configuration.customEffects = CustomEffectChain(effects)
        return configuration
    }

    /// Свои эффекты просят у источника только то, что им нужно.
    @Test func requirementsFollowCapabilities() throws {
        #expect(configuration([try WhiteFormat.effect()]).requirements.isEmpty)
        #expect(configuration([try WhiteFormat.effect(area: .person)]).requirements == [.personMask])
        #expect(configuration([try WhiteFormat.effect(area: .person)], depth: true).requirements == [.depth, .personMask])
        #expect(configuration([try WhiteFormat.effect(area: .person)], depth: true, infrared: true).requirements == [.depth])
        #expect(configuration([try WhiteFormat.effect(needs: .face)]).requirements == [.faceLandmarks])
        #expect(configuration([try WhiteFormat.effect(needs: .avatarRig)]).requirements == [.avatarRig])
        #expect(configuration([try WhiteFormat.effect(needs: .depth)], depth: true).requirements == [.depth])
        // Голограмме маска не нужна, а эффекту по человеку поверх неё — нужна.
        let hologram = configuration([try WhiteFormat.effect(area: .person)], depth: true) { $0.privacy = .hologram }
        #expect(hologram.requirements == [.depth, .personMask])
    }

    /// Недоступный эффект ничего не включает и кадр не меняет: глубина на вебке.
    @Test func unavailableEffectDoesNothing() throws {
        let configuration = configuration([try WhiteFormat.effect(needs: .depth)])
        #expect(!configuration.isActive)
        #expect(configuration.requirements.isEmpty)
        #expect(EffectProcessor().process(VideoFrame(pixelBuffer: try checkerFrame()), configuration: configuration) == nil)
    }

    /// Свой эффект — поверх замены фона: по фону белый, человек как был.
    @Test func appliedAfterPersonEffect() throws {
        let source = try checkerFrame()
        let frame = VideoFrame(pixelBuffer: source, personMask: personMask())
        let configuration = configuration([try WhiteFormat.effect(area: .background)]) {
            $0.background = .remove
            $0.removeColor = .init(red: 0, green: 1, blue: 0)
        }
        let out = try #require(EffectProcessor().process(frame, configuration: configuration))
        #expect(try SyntheticFrames.pixel(out, 2, 2) == [255, 255, 255])
        #expect(try SyntheticFrames.pixel(out, 31, 29) == SyntheticFrames.pixel(source, 31, 29))
    }

    /// Маска нужна только своему эффекту: фон без настроек остаётся как был.
    @Test func maskForCustomEffectKeepsBackground() throws {
        let source = try checkerFrame()
        let frame = VideoFrame(pixelBuffer: source, personMask: personMask())
        let out = try #require(EffectProcessor().process(frame, configuration: configuration([try WhiteFormat.effect(area: .person)])))
        #expect(try SyntheticFrames.pixel(out, 31, 29) == [255, 255, 255])
        #expect(try SyntheticFrames.pixel(out, 2, 2) == SyntheticFrames.pixel(source, 2, 2))
    }
}
