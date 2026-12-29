import CoreImage
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoTestSupport
@testable import ZorkoProcessing

func privacyConfiguration(_ privacy: EffectSettings.Privacy, depth: Bool = false) -> EffectsConfiguration {
    var settings = EffectSettings()
    settings.privacy = privacy
    return EffectsConfiguration(settings: settings, sourceHasDepth: depth)
}

/// Аватар — белый квадрат на месте лица.
private struct WhiteAvatarFormat: AvatarFormat {
    struct Renderer: AvatarRenderer {
        let hasBody: Bool

        func render(_ rig: AvatarRig, size: CGSize) -> CIImage? {
            let face = rig.faceRect
            return CIImage(color: .white).cropped(to: CGRect(x: face.minX * size.width, y: face.minY * size.height,
                                                             width: face.width * size.width, height: face.height * size.height))
        }
    }

    let id = "test.avatar"
    let version = 1
    let title = "Аватар"
    let importTypes = ["avatar"]
    var hasBody = false

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["model": file]
    }

    func makeRenderer(_: [String: Data]) throws -> any AvatarRenderer {
        Renderer(hasBody: hasBody)
    }

    static func effect(area: CustomEffect.Area = .frame, hasBody: Bool = false) throws -> LoadedEffect {
        let registry = EffectFormatRegistry([WhiteAvatarFormat(hasBody: hasBody)])
        var package = try EffectPackage.open(EffectFile(name: "a.avatar", data: Data()), registry: registry).package
        package.effect.area = area
        return try package.load(registry)
    }
}

@Suite struct PrivacyTests {
    @Test func requirements() {
        #expect(privacyConfiguration(.silhouette).requirements == [.personMask])
        #expect(privacyConfiguration(.stylized, depth: true).requirements == [.depth, .personMask])
        #expect(privacyConfiguration(.hologram, depth: true).requirements == [.depth])
        // Голограмма без глубины недоступна: ничего не включаем.
        #expect(privacyConfiguration(.hologram).requirements.isEmpty)
        #expect(!privacyConfiguration(.hologram).isActive)
    }

    /// Силуэт: человек залит цветом, по краю светлый контур, фон как был.
    @Test func silhouetteFillsPersonAndKeepsBackground() throws {
        let source = try checkerFrame()
        var config = privacyConfiguration(.silhouette)
        config.settings.silhouetteColor = .init(red: 0, green: 0, blue: 1)
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: source, personMask: personMask()),
                                                         configuration: config))
        #expect(try SyntheticFrames.pixel(out, 31, 29) == [0, 0, 255])
        #expect(try SyntheticFrames.pixel(out, 3, 3) == SyntheticFrames.pixel(source, 3, 3))
        // Край маски (x = 16) — контур светлее заливки.
        let edge = try SyntheticFrames.pixel(out, 16, 30)
        #expect(edge[0] > 150 && edge[1] > 150)
    }

    /// Стилизация меняет человека, фон остаётся.
    @Test func stylizedChangesPersonOnly() throws {
        let source = try SyntheticFrames.make(width: 64, height: 48) { x, y in
            (UInt8(x * 4), UInt8(y * 5), 90)
        }
        let out = try #require(EffectProcessor().process(VideoFrame(pixelBuffer: source, personMask: personMask()),
                                                         configuration: privacyConfiguration(.stylized)))
        var changed = 0
        for x in 24 ..< 40 {
            if try SyntheticFrames.pixel(out, x, 30) != SyntheticFrames.pixel(source, x, 30) {
                changed += 1
            }
        }
        #expect(changed > 8)
        #expect(try SyntheticFrames.pixel(out, 3, 3) == SyntheticFrames.pixel(source, 3, 3))
    }

    /// Аватар — обычный эффект поверх любого режима приватности: сам целый при любой сохранённой области, а человека
    /// вокруг него и без лица в кадре режим прячет как обычно.
    @Test(arguments: EffectSettings.Privacy.allCases, CustomEffect.Area.allCases)
    func avatarWorksWithAnyPrivacy(privacy: EffectSettings.Privacy, area: CustomEffect.Area) throws {
        var config = privacyConfiguration(privacy, depth: privacy == .hologram)
        config.settings.silhouetteColor = .init(red: 0, green: 0, blue: 1)
        var frame = VideoFrame(pixelBuffer: try checkerFrame(), depth: syntheticDepth(), personMask: personMask())
        let plain = EffectProcessor().process(frame, configuration: config) ?? frame.pixelBuffer
        let requirements = config.requirements
        config.customEffects = CustomEffectChain([try WhiteAvatarFormat.effect(area: area)])
        #expect(config.requirements == requirements.union(.avatarRig))
        let lost = try #require(EffectProcessor().process(frame, configuration: config))
        // Аватар — x 32..<64, y 20..<28: половина на человеке, половина на фоне.
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.5, y: 20.0 / 48, width: 0.5, height: 8.0 / 48))
        let shown = try #require(EffectProcessor().process(frame, configuration: config))
        for x in [40, 58] {
            #expect(try SyntheticFrames.pixel(shown, x, 24) == [255, 255, 255])
            #expect(try SyntheticFrames.pixel(lost, x, 24) == SyntheticFrames.pixel(plain, x, 24))
        }
        for x in [3, 26, 27] {
            #expect(try SyntheticFrames.pixel(shown, x, 38) == SyntheticFrames.pixel(plain, x, 38))
        }
        if privacy == .silhouette {
            #expect(try SyntheticFrames.pixel(shown, 26, 38) == [0, 0, 255])
        }
    }

    /// Сохранённый режим «Аватар» (его убрали) читается как «Силуэт», а настоящие глаза и рот не открываются.
    @Test func removedAvatarModeBecomesSilhouette() throws {
        func decode(_ privacy: String) throws -> EffectSettings {
            let json = #"{"privacy":"\#(privacy)","showFaceFeatures":true,"background":"blur"}"#
            return try JSONDecoder().decode(EffectSettings.self, from: Data(json.utf8))
        }
        let migrated = try decode("avatar")
        #expect(migrated.privacy == .silhouette && !migrated.showFaceFeatures)
        #expect(migrated.background == .blur)
        #expect(try decode("silhouette").showFaceFeatures)
        #expect(!EffectSettings.Privacy.allCases.map(\.rawValue).contains("avatar"))
    }

    @Test func settingsDecodeWithoutPrivacyFields() throws {
        let settings = try JSONDecoder().decode(EffectSettings.self, from: Data(#"{"background":"remove"}"#.utf8))
        #expect(settings.privacy == .off)
        #expect(settings.hologramStyle == .lines)
        #expect(!settings.nightMode)
        #expect(settings.irBrightness == nil)
    }
}

/// Аватар с телом заменяет человека целиком: руки и плечи вокруг него — фон. Кадр 64×48, человек — x 16..<48, y 8..<48,
/// аватар — квадрат x 28..<36, y 20..<28 внутри него.
@Suite struct AvatarBodyBackgroundTests {
    static let backgrounds: [EffectSettings.Background] = [.blur, .replace, .remove]
    /// Точка человека вне аватара, вдали от растушёванного края маски.
    static let body = (x: 24, y: 40)

    static func configuration(_ background: EffectSettings.Background, _ privacy: EffectSettings.Privacy = .off,
                              depth: Bool = false) -> EffectsConfiguration {
        var configuration = privacyConfiguration(privacy, depth: depth)
        configuration.settings.background = background
        configuration.settings.blurStrength = 0
        configuration.settings.removeColor = .init(red: 0, green: 0, blue: 0)
        configuration.settings.silhouetteColor = .init(red: 0, green: 0, blue: 1)
        return configuration
    }

    static func rig(opacity: Double = 1) -> AvatarRig {
        AvatarRig(faceRect: CGRect(x: 28.0 / 64, y: 20.0 / 48, width: 8.0 / 64, height: 8.0 / 48), opacity: opacity)
    }

    /// Кадр: `body` — аватар с телом, только голова или без аватара (nil).
    static func render(_ configuration: EffectsConfiguration, body: Bool?, rig: AvatarRig? = rig(),
                       mask: CVPixelBuffer? = personMask()) throws -> CVPixelBuffer {
        var configuration = configuration
        if let body {
            configuration.customEffects = CustomEffectChain([try WhiteAvatarFormat.effect(hasBody: body)])
        }
        var frame = VideoFrame(pixelBuffer: try checkerFrame(), depth: syntheticDepth(), personMask: mask)
        frame.avatarRig = rig
        let output = EffectProcessor().process(frame, configuration: configuration)
        return try #require(output)
    }

    static func isClose(_ first: CVPixelBuffer, _ second: CVPixelBuffer, _ point: (x: Int, y: Int)) throws -> Bool {
        let one = try SyntheticFrames.pixel(first, point.x, point.y), two = try SyntheticFrames.pixel(second, point.x, point.y)
        return zip(one, two).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
    }

    /// Настоящее тело вне аватара закрыто фоном; с аватаром-головой оно на месте, как и раньше.
    @Test(arguments: backgrounds)
    func bodyBecomesBackground(background: EffectSettings.Background) throws {
        let configuration = Self.configuration(background)
        let onlyBackground = try Self.render(configuration, body: nil, mask: Mask8(width: 64, height: 48).pixelBuffer())
        let plain = try Self.render(configuration, body: nil)
        let whole = try Self.render(configuration, body: true), head = try Self.render(configuration, body: false)
        for point in [Self.body, (x: 40, y: 12), (x: 17, y: 30), (x: 3, y: 3)] {
            #expect(try Self.isClose(whole, onlyBackground, point))
            #expect(try Self.isClose(head, plain, point))
        }
        #expect(try !Self.isClose(whole, plain, Self.body))
        #expect(try SyntheticFrames.pixel(whole, 32, 24) == [255, 255, 255])
        // Фон не меняют — и аватар с телом ничего вокруг себя не трогает.
        let untouched = try Self.render(Self.configuration(.off, .silhouette), body: true)
        #expect(try SyntheticFrames.pixel(untouched, Self.body.x, Self.body.y) == [0, 0, 255])
    }

    /// Превью нового аватара — без прежнего: он выключится.
    @Test func previewReplacesAvatar() throws {
        let card = try #require(CapturedFrame.testCard())
        let avatar = try WhiteAvatarFormat.effect(hasBody: true)
        let clean = try #require(EffectPreview.make(avatar, on: card))
        var large = avatar.effect
        large.content = .format(.init(id: "test.avatar", version: 1, parameters: ["scale": 2]))
        var configuration = card.configuration
        configuration.customEffects = CustomEffectChain([avatar.updated(with: large)])
        let live = CapturedFrame(frame: card.frame, configuration: configuration)
        let preview = try #require(EffectPreview.make(avatar, on: live))
        let bytes = [clean.result, preview.result, preview.original].map { $0.dataProvider?.data as Data? }
        #expect(bytes[0] != nil && bytes[0] == bytes[1] && bytes[1] != bytes[2])
    }

    /// Силуэт и стилизация: при замене человека нет вовсе, при размытии размывается уже закрытый человек.
    @Test func privacyStaysPrivate() throws {
        for privacy in [EffectSettings.Privacy.silhouette, .stylized] {
            let shown = try Self.render(Self.configuration(.remove, privacy), body: true)
            #expect(try SyntheticFrames.pixel(shown, Self.body.x, Self.body.y) == [0, 0, 0])
        }
        let blurred = try SyntheticFrames.pixel(try Self.render(Self.configuration(.blur, .silhouette), body: true), 32, 34)
        #expect(blurred[2] > 200 && blurred[0] < 60)
        // Голограмма рисуется вместо всего кадра, фон к ней не относится.
        let hologram = Self.configuration(.remove, .hologram, depth: true)
        #expect(try Self.isClose(try Self.render(hologram, body: true), try Self.render(hologram, body: nil), Self.body))
    }

    /// Аватар гаснет — фон плавно возвращается к маске человека, без скачка в конце.
    @Test func fadeReturnsToPersonMask() throws {
        let configuration = Self.configuration(.remove)
        let levels = try (0 ... 10).reversed().map { tenths in
            let frame = try Self.render(configuration, body: true, rig: Self.rig(opacity: Double(tenths) / 10))
            return Int(try SyntheticFrames.pixel(frame, Self.body.x, Self.body.y)[0])
        }
        #expect(levels.first == 0 && levels.last.map { $0 > 250 } == true, "\(levels)")
        #expect(zip(levels, levels.dropFirst()).allSatisfy { (15 ... 36).contains($1 - $0) })
        let lost = try Self.render(configuration, body: true, rig: nil), plain = try Self.render(configuration, body: nil)
        #expect(try SyntheticFrames.pixel(lost, Self.body.x, Self.body.y) == SyntheticFrames.pixel(plain, Self.body.x, Self.body.y))
    }
}

@Suite struct HologramTests {
    /// Человек ближе границы нарисован строками, фон дальше границы и дыры — чёрные.
    @Test func linesForNearBlackForFar() throws {
        let renderer = try #require(HologramRenderer())
        let depth = syntheticDepth(person: 800, background: 3000) { mm in
            mm[30 * 64 + 40] = DepthFrame.noValue
        }
        let out = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines))
        #expect(CVPixelBufferGetWidth(out) == 64)
        // Строка 30 делится на 3 — яркая; внутри силуэта, далеко от края.
        let line = try SyntheticFrames.pixel(out, 30, 30)
        #expect(line[1] > 120 && line[2] > 120)
        let between = try SyntheticFrames.pixel(out, 30, 31)
        #expect(Int(between[2]) < Int(line[2]))
        #expect(try SyntheticFrames.pixel(out, 4, 4) == [0, 0, 0])
        #expect(try SyntheticFrames.pixel(out, 40, 30) == [0, 0, 0])
    }

    @Test func pointsStyleLeavesGaps() throws {
        let renderer = try #require(HologramRenderer())
        let out = try #require(renderer.render(depth: syntheticDepth(), farMillimeters: 1200, style: .points))
        #expect(try SyntheticFrames.pixel(out, 32, 32)[2] > 100)
        #expect(try SyntheticFrames.pixel(out, 34, 34) == [0, 0, 0])
    }

    /// Центр головы по глубине: верх силуэта и середина по ширине в полосе под ним.
    @Test func headCenterFromDepth() throws {
        let center = try #require(HologramRenderer.headCenter(syntheticDepth(), farMillimeters: 1200))
        #expect(abs(center.x - 30) < 2 && abs(center.y - 11) < 2)
        #expect(HologramRenderer.headCenter(syntheticDepth(person: 3000), farMillimeters: 1200) == nil)
    }

    func litPixels(_ buffer: CVPixelBuffer, where include: (Int, Int) -> Bool = { _, _ in true }) throws -> [[UInt8]] {
        var pixels: [[UInt8]] = []
        for y in 0 ..< CVPixelBufferGetHeight(buffer) {
            for x in 0 ..< CVPixelBufferGetWidth(buffer) where include(x, y) {
                pixels.append(try SyntheticFrames.pixel(buffer, x, y))
            }
        }
        return pixels
    }

    /// В такт речи строки колышутся волной от рта; без речи кадр тот же, что раньше.
    @Test func speechWavesLines() throws {
        let renderer = try #require(HologramRenderer())
        let depth = syntheticDepth()
        let mouth = CGPoint(x: 0.5, y: 0.7)
        let silent = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines, mouth: mouth, time: 1))
        let silentPixels = try litPixels(silent)
        let plain = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines, time: 1))
        #expect(try litPixels(plain) == silentPixels)
        let speaking = try #require(renderer.render(depth: depth, farMillimeters: 1200, style: .lines,
                                                    speech: SpeechPulse(pulse: 1, flash: 0, tone: 0.5), mouth: mouth,
                                                    time: 1.1))
        let speakingPixels = try litPixels(speaking)
        let changed = zip(speakingPixels, silentPixels).filter { $0 != $1 }.count
        #expect(changed > 60, "изменилось пикселей: \(changed)")
        // Гребень волны ярче любой строки без речи (у голубого растёт красный канал).
        let silentMax = silentPixels.map { $0[2] }.max() ?? 0
        #expect((speakingPixels.map { $0[2] }.max() ?? 0) > silentMax + 30)
    }

    /// На пике речи точки разлетаются: появляются за пределами силуэта.
    @Test func speechScattersPoints() throws {
        let renderer = try #require(HologramRenderer())
        let outside: (Int, Int) -> Bool = { x, y in x < 14 || x > 49 || y < 6 }
        let silent = try #require(renderer.render(depth: syntheticDepth(), farMillimeters: 1200, style: .points, time: 1))
        #expect(try litPixels(silent, where: outside).allSatisfy { $0 == [0, 0, 0] })
        let peak = try #require(renderer.render(depth: syntheticDepth(), farMillimeters: 1200, style: .points,
                                                speech: SpeechPulse(pulse: 1, flash: 1, tone: 0.5), time: 1))
        #expect(try litPixels(peak, where: outside).contains { $0 != [0, 0, 0] })
    }

    /// Через процессор голограмма заменяет весь кадр; глубины ещё нет — чёрный кадр, не живое видео.
    @Test func hologramReplacesFrame() throws {
        let processor = EffectProcessor()
        let config = privacyConfiguration(.hologram, depth: true)
        let source = try checkerFrame()
        let out = try #require(processor.process(VideoFrame(pixelBuffer: source, depth: syntheticDepth()),
                                                 configuration: config))
        #expect(try SyntheticFrames.pixel(out, 2, 2)[2] < 40)
        let empty = try #require(processor.process(VideoFrame(pixelBuffer: source), configuration: config))
        #expect(try SyntheticFrames.pixel(empty, 31, 29) == [0, 0, 0])
    }
}
