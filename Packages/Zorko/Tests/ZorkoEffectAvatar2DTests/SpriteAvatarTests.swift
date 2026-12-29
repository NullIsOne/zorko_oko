import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ZorkoCore
import ZorkoEffects
import ZorkoEffectShader
import ZorkoProcessing
import ZorkoShaderCompiler
import ZorkoTestSupport
@testable import ZorkoEffectAvatar2D

/// Простой персонаж для проверок: холст 100×100, лицо — средняя четверть, картинки — цветные квадраты.
enum Fake {
    static let red: [CGFloat] = [1, 0, 0], green: [CGFloat] = [0, 1, 0], blue: [CGFloat] = [0, 0, 1]
    static let colors = ["red.png": red, "green.png": green, "blue.png": blue]
    static let face = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)

    static func png(_ color: [CGFloat], side: Int = 20) -> Data {
        let data = NSMutableData()
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        if let image = context.makeImage() {
            CGImageDestinationAddImage(destination, image, nil)
        }
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }

    static func json(_ layers: String, face: String = "[25, 25, 50, 50]", version: Int = 1) -> String {
        #"{"version": \#(version), "canvas": [100, 100], "face": \#(face), "layers": [\#(layers)]}"#
    }

    /// Архив аватара; `folder` — как у папки, сжатой в Finder.
    static func archive(_ json: String, folder: String = "", files: [String: Data]? = nil) throws -> EffectFile {
        let images = files ?? colors.mapValues { png($0) }
        let entries = [ZipArchive.Entry(path: folder + "avatar.json", data: Data(json.utf8))]
            + images.sorted { $0.key < $1.key }.map { ZipArchive.Entry(path: folder + $0.key, data: $0.value) }
        return EffectFile(name: "a.zip", data: try ZipArchive.write(entries))
    }

    static func open(_ file: EffectFile) throws -> LoadedEffect {
        try EffectPackage.open(file, registry: EffectFormatRegistry([SpriteAvatarFormat()])).loaded
    }

    /// Цвет точки кадра 200×200 (y сверху): чёрный кадр с аватаром. Масштаб — 0,8 точки кадра на точку холста.
    static func pixel(_ effect: LoadedEffect, _ rig: AvatarRig, _ x: Int, _ y: Int) -> [Int] {
        let extent = CGRect(x: 0, y: 0, width: 200, height: 200)
        var frame = EffectFrame(image: CIImage(color: .black).cropped(to: extent))
        frame.avatarRig = rig
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        var bytes: [UInt8] = [0, 0, 0, 0]
        context.render(effect.apply(to: frame), toBitmap: &bytes, rowBytes: 4,
                       bounds: CGRect(x: x, y: 199 - y, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return bytes.prefix(3).map { Int($0) }
    }
}

@Suite struct SpriteAvatarRenderTests {
    /// Лицо холста ложится на лицо кадра, y холста — сверху, наклон — против часовой.
    @Test func placement() throws {
        let layers = #"{"image": "red.png", "at": [50, 50]}, {"image": "blue.png", "at": [90, 10]}"#
        let effect = try Fake.open(try Fake.archive(Fake.json(layers)))
        let rig = AvatarRig(faceRect: Fake.face)
        #expect(Fake.pixel(effect, rig, 100, 100) == [255, 0, 0])
        #expect(Fake.pixel(effect, rig, 132, 68) == [0, 0, 255])
        #expect(Fake.pixel(effect, rig, 100, 68) == [0, 0, 0])
        var turned = rig
        turned.roll = .pi / 2
        #expect(Fake.pixel(effect, turned, 68, 68) == [0, 0, 255])
        #expect(Fake.pixel(effect, turned, 132, 68) == [0, 0, 0])
    }

    /// Картинка слоя выбирается мимикой, null — пусто; размер из описания важнее размера картинки.
    @Test func framesFollowDriver() throws {
        let mouth = #"{"frames": [null, "red.png", "green.png"], "driver": "mouth", "at": [50, 50], "size": [60, 60]}"#
        let effect = try Fake.open(try Fake.archive(Fake.json(mouth)))
        for (open, color) in [(0.0, [0, 0, 0]), (0.5, [255, 0, 0]), (1, [0, 255, 0])] {
            #expect(Fake.pixel(effect, AvatarRig(faceRect: Fake.face, mouthOpen: open), 118, 100) == color)
        }
        let eyes = #"{"frames": ["red.png", "green.png"], "driver": "leftEye", "at": [20, 50]}, "#
            + #"{"frames": ["red.png", "green.png"], "driver": "rightEye", "at": [80, 50]}"#
        let wink = AvatarRig(faceRect: Fake.face, leftEyeOpen: 0, rightEyeOpen: 1)
        let face = try Fake.open(try Fake.archive(Fake.json(eyes)))
        #expect(Fake.pixel(face, wink, 76, 100) == [255, 0, 0])
        #expect(Fake.pixel(face, wink, 124, 100) == [0, 255, 0])
    }

    /// Взгляд, брови и поворот головы двигают свои слои: вправо и вверх.
    @Test(arguments: [(#""gaze": [40, 0]"#, AvatarRig(faceRect: Fake.face, gaze: CGPoint(x: 1, y: 0)), 132, 100),
                      (#""gaze": [0, 40]"#, AvatarRig(faceRect: Fake.face, gaze: CGPoint(x: 0, y: 1)), 100, 68),
                      (#""brow": 40"#, AvatarRig(faceRect: Fake.face, browRaise: 1), 100, 68),
                      (#""depth": 80"#, AvatarRig(faceRect: Fake.face, yaw: .pi / 6), 132, 100),
                      (#""depth": 80"#, AvatarRig(faceRect: Fake.face, pitch: .pi / 6), 100, 68)])
    func shifts(field: String, rig: AvatarRig, x: Int, y: Int) throws {
        let effect = try Fake.open(try Fake.archive(Fake.json(#"{"image": "red.png", "at": [50, 50], \#(field)}"#)))
        #expect(Fake.pixel(effect, rig, x, y) == [255, 0, 0])
        #expect(Fake.pixel(effect, AvatarRig(faceRect: Fake.face), x, y) == [0, 0, 0])
    }
}

/// Тело: красный квадрат под шеей (50, 85). Масштаб — 0,8 точки кадра на точку холста.
@Suite struct SpriteAvatarBodyTests {
    static let body = #"{"image": "red.png", "at": [50, 90], "attach": "body"}"#
    static let frame = CGSize(width: 200, height: 200)

    /// Кадр 200×200, лицо холста 50×50 — 40×40 в кадре, шея на 28 точек ниже середины лица.
    static func json(_ layers: String = body, fields: String = #""neck": [50, 85]"#) -> String {
        Fake.json(layers).replacingOccurrences(of: #""layers""#, with: "\(fields), \"layers\"")
    }

    static func avatar(_ layers: String = body, fields: String = #""neck": [50, 85]"#) throws -> LoadedEffect {
        try Fake.open(try Fake.archive(json(layers, fields: fields)))
    }

    static func renderer(_ layers: String = body, fields: String = #""neck": [50, 85]"#) throws -> SpriteAvatarRenderer {
        SpriteAvatarRenderer(try AvatarDescription(parsing: Data(json(layers, fields: fields).utf8)), pictures: [:])
    }

    /// Человек наклонил голову вокруг основания шеи: лицо ушло вбок, тело стоит и не наклонилось.
    @Test(arguments: [-0.6, 0.6])
    func tiltLeavesBodyInPlace(roll: Double) throws {
        let effect = try Self.avatar()
        // Основание шеи в кадре — (100, 72) снизу; середина лица — на 28 точек от него вдоль головы.
        let center = CGPoint(x: 100 - 28 * sin(roll), y: 72 + 28 * cos(roll))
        let face = CGRect(x: center.x / 200 - 0.1, y: center.y / 200 - 0.1, width: 0.2, height: 0.2)
        let rig = AvatarRig(faceRect: face, roll: roll)
        // Квадрат 16×16 с серединой (100, 132) сверху: углы на месте — значит, не повёрнут.
        for (x, y) in [(94, 126), (106, 126), (94, 138), (106, 138)] {
            #expect(Fake.pixel(effect, rig, x, y) == [255, 0, 0])
        }
        for (x, y) in [(90, 132), (110, 132), (100, 122), (100, 142)] {
            #expect(Fake.pixel(effect, rig, x, y) == [0, 0, 0])
        }
        // Та же картинка на голове наклоняется вокруг шеи, но слабее, чем человек.
        let head = try Self.avatar(Self.body + #", {"image": "blue.png", "at": [50, 25]}"#)
        let shown = try Self.renderer().shownTilt(roll)
        #expect(abs(shown) < abs(roll) * 0.6 && shown * roll > 0)
        #expect(Fake.pixel(head, rig, Int(100 - 48 * sin(shown)), Int(128 - 48 * cos(shown))) == [0, 0, 255])
        #expect(Fake.pixel(head, rig, Int(100 - 48 * sin(roll)), Int(128 - 48 * cos(roll))) == [0, 0, 0])
    }

    /// Шея головы и шея тела — одна точка кадра при любом наклоне, рывке и размере, где бы её ни поставило описание.
    @Test(arguments: [-1.2, -0.45, 0, 0.1, 0.45, 1.2])
    func neckStaysTogether(roll: Double) throws {
        let slow = AvatarRig.Pose(faceRect: CGRect(x: 0.2, y: 0.5, width: 0.15, height: 0.18), roll: -roll / 2)
        for neck in ["[50, 85]", "[60, 70]"] {
            let renderer = try Self.renderer(fields: "\"neck\": \(neck)")
            for rig in [AvatarRig(faceRect: Fake.face, roll: roll), AvatarRig(faceRect: Fake.face, roll: roll, slowPose: slow)] {
                let (head, body) = try #require(renderer.placements(rig, size: Self.frame))
                let own = renderer.neck.applying(head.transform), joint = renderer.neck.applying(body.transform)
                #expect(hypot(own.x - joint.x, own.y - joint.y) < 0.001 && head.scale == body.scale)
                // Тело прямое.
                #expect(abs(body.transform.b) < 1e-9)
            }
        }
    }

    /// Наклон слабее настоящего и не выходит за предел; `tilt` и `maxTilt` его меняют, голова без тела — как есть.
    @Test func tiltIsLimited() throws {
        let degree = Double.pi / 180, usual = try Self.renderer()
        #expect(abs(usual.shownTilt(5 * degree) - 3 * degree) < 0.1 * degree)
        let steps = stride(from: 0.0, through: 170, by: 5).map { usual.shownTilt($0 * degree) }
        #expect(steps == steps.sorted() && steps.allSatisfy { $0 <= 18 * degree })
        #expect(usual.shownTilt(-0.5) == -usual.shownTilt(0.5))
        let own = try Self.renderer(fields: #""tilt": 1, "maxTilt": 30"#)
        #expect(own.shownTilt(170 * degree) > 29 * degree && own.shownTilt(170 * degree) <= 30 * degree)
        #expect(try Self.renderer(fields: #""tilt": 0"#).shownTilt(1) == 0)
        let head = #"{"image": "red.png", "at": [50, 50]}"#
        #expect(try Self.renderer(head).shownTilt(1) == 1)
        #expect(try Self.renderer(head, fields: #""tilt": 0.5"#).shownTilt(1) == 0.5)
    }

    /// Персонаж с телом стоит по медленной позе целиком, но не дальше предела от человека: при рывке идёт следом.
    @Test func avatarFollowsSlowPose() throws {
        let effect = try Self.avatar(Self.body + #", {"image": "blue.png", "at": [50, 40]}"#)
        func rig(lag: Double) -> AvatarRig {
            AvatarRig(faceRect: Fake.face, slowPose: AvatarRig.Pose(faceRect: Fake.face.offsetBy(dx: -lag / 200, dy: 0), roll: 0))
        }
        #expect(Fake.pixel(effect, rig(lag: 4), 89, 132) == [255, 0, 0])
        #expect(Fake.pixel(effect, rig(lag: 4), 105, 132) == [0, 0, 0])
        // Предел — 0,3 от лица 40 точек: 12 точек, а не 60. Голова — вместе с телом.
        for (y, color) in [(132, [255, 0, 0]), (92, [0, 0, 255])] {
            #expect(Fake.pixel(effect, rig(lag: 60), 82, y) == color)
            #expect(Fake.pixel(effect, rig(lag: 60), 94, y) == color)
            #expect(Fake.pixel(effect, rig(lag: 60), 78, y) == [0, 0, 0])
        }
    }

    /// Размер — от медленной позы: лицо приблизилось рывком, персонаж ещё прежний.
    @Test func bodyScalesSlowly() throws {
        let effect = try Self.avatar(#"{"image": "red.png", "at": [50, 85], "attach": "body"}"#)
        let near = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        let rig = AvatarRig(faceRect: near, slowPose: AvatarRig.Pose(faceRect: Fake.face, roll: 0))
        // Шея крупной головы — (100, 156) сверху; квадрат тела — 16 точек, а не 32, и отстал вверх на предел, 24.
        #expect(Fake.pixel(effect, rig, 100, 132) == [255, 0, 0])
        #expect(Fake.pixel(effect, rig, 112, 132) == [0, 0, 0])
        var caught = rig
        caught.slowPose = nil
        #expect(Fake.pixel(effect, caught, 112, 156) == [255, 0, 0])
    }

    /// Описания без привязки — голова, как раньше: наклон и поворот действуют, медленная поза — нет.
    @Test func oldDescriptionIsHead() throws {
        let layer = #"{"image": "red.png", "at": [50, 90], "depth": 40"#
        let old = try Fake.open(try Fake.archive(Fake.json(layer + "}")))
        let explicit = try Self.avatar(layer + #", "attach": "head"}"#)
        let slow = AvatarRig.Pose(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1), roll: 0)
        let rig = AvatarRig(faceRect: Fake.face, roll: .pi / 2, yaw: .pi / 6, slowPose: slow)
        for effect in [old, explicit] {
            // Точка в 32 под лицом после поворота на 90° — справа, сдвиг поворота головы (16) — вверх.
            #expect(Fake.pixel(effect, rig, 132, 84) == [255, 0, 0])
            #expect(Fake.pixel(effect, rig, 100, 132) == [0, 0, 0])
        }
        #expect(!old.replacesPerson && !explicit.replacesPerson)
        #expect(try Self.avatar().replacesPerson)
        #expect(CatSample.description.neck == nil && CatSample.description.layers.allSatisfy { $0.attach == nil })
    }
}

@Suite struct SpriteAvatarImportTests {
    /// Папка, сжатая в Finder, и лишние файлы в ней — не помеха; в библиотеку попадает только нужное.
    @Test func finderFolder() throws {
        var file = try Fake.archive(Fake.json(#"{"image": "red.png", "at": [50, 50]}"#), folder: "Мой аватар/")
        #expect(Set(try SpriteAvatarFormat().resources(from: file).keys) == ["avatar", "red.png"])
        #expect(try Fake.open(file).capabilities == .avatarRig)
        file.data = Data([1, 2, 3])
        #expect(throws: EffectError.damagedPackage) { try Fake.open(file) }
    }

    @Test func missingAndForeignFiles() throws {
        #expect(throws: EffectError.missingFile("avatar.json")) {
            try Fake.open(EffectFile(name: "a.zip", data: try ZipArchive.write([.init(path: "red.png", data: Fake.png(Fake.red))])))
        }
        #expect(throws: EffectError.missingFile("hat.png")) {
            try Fake.open(try Fake.archive(Fake.json(#"{"image": "hat.png", "at": [50, 50]}"#)))
        }
        for name in ["a.svg", "a.png"] {
            let error = #expect(throws: EffectError.self) {
                try Fake.open(try Fake.archive(Fake.json(#"{"image": "\#(name)", "at": [50, 50]}"#), files: [name: Data("<svg/>".utf8)]))
            }
            #expect(error?.errorDescription?.contains(name) == true)
        }
    }

    /// Битое описание — отказ с причиной, а не пустой аватар.
    @Test(arguments: [
        ("[]", "не JSON"),
        (Fake.json(""), "слоёв"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50], "dpeth": 5}"#), "«dpeth»"),
        (Fake.json(#"{"image": "red.png"}"#), "layers.1.at"),
        (Fake.json(#"{"image": "red.png", "at": [50]}"#), "at и gaze"),
        (Fake.json(#"{"at": [50, 50]}"#), "image или frames"),
        (Fake.json(#"{"frames": ["red.png", null], "at": [50, 50]}"#), "driver"),
        (Fake.json(#"{"frames": ["red.png", null], "driver": "nose", "at": [50, 50]}"#), "driver"),
        (Fake.json(#"{"image": "red.png", "driver": "mouth", "at": [50, 50]}"#), "driver"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50], "size": [0, 5]}"#), "size"),
        (Fake.json(#"{"image": "../red.png", "at": [50, 50]}"#), "небезопасный путь"),
        (Fake.json(#"{"frames": [null, null], "driver": "mouth", "at": [50, 50]}"#), "ни одной картинки"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50], "attach": "leg"}"#), "attach"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50], "attach": "body", "depth": 5}"#), "attach — body"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50]}"#).replacingOccurrences(of: "\"layers\"", with: "\"neck\": [5], \"layers\""),
         "neck"),
        (SpriteAvatarBodyTests.json(fields: #""tilt": 1.5"#), "tilt"),
        (SpriteAvatarBodyTests.json(fields: #""maxTilt": 0"#), "maxTilt"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50]}"#, face: "[60, 60, 50, 50]"), "face"),
        (Fake.json(#"{"image": "red.png", "at": [50, 50]}"#, version: 2), "новой версии"),
    ])
    func brokenDescription(json: String, reason: String) throws {
        let file = try Fake.archive(json)
        let error = #expect(throws: EffectError.self) { try Fake.open(file) }
        #expect(error?.errorDescription?.contains(reason) == true, "\(error?.errorDescription ?? "")")
    }

    /// Пакет `.zorkoeffect` хранит описание и картинки и открывается обратно.
    @Test func packageRoundTrip() throws {
        let registry = EffectFormatRegistry([SpriteAvatarFormat()])
        let sample = try #require(registry.samples.first)
        let package = try EffectPackage.open(sample.makeFile(), registry: registry).package
        #expect(package.files.count == CatSample.Part.allCases.count + 1)
        let file = EffectFile(name: "x.zorkoeffect", data: try package.archive())
        #expect(try EffectPackage.open(file, registry: registry).package == package)
    }
}

/// Аватары на настоящем пути кадра. С `TEST_RUNNER_ZORKO_AVATARS=/путь/к/zorko-avatars` — ещё и персонажи из
/// `sprites` этой папки; картинки поз складываются в её `renders`. В репозиторий они не попадают.
@Suite(.serialized) struct SpriteAvatarFrameTests {
    static let folder = ProcessInfo.processInfo.environment["ZORKO_AVATARS"].map { URL(fileURLWithPath: $0) }

    static let poses: [(name: String, rig: AvatarRig)] = {
        let face = CGRect(x: 0.4, y: 0.38, width: 0.2, height: 0.27)
        return [("calm", AvatarRig(faceRect: face)),
                ("talk", AvatarRig(faceRect: face, gaze: CGPoint(x: 1, y: 0), mouthOpen: 1, browRaise: 1, yaw: 0.5)),
                ("half", AvatarRig(faceRect: face, leftEyeOpen: 0.5, rightEyeOpen: 0.5, mouthOpen: 0.5, roll: 0.3)),
                ("tilt", tilted(face, roll: -0.45)),
                ("blink", AvatarRig(faceRect: face, leftEyeOpen: 0, rightEyeOpen: 0, mouthOpen: 0.3, pitch: -0.4))]
    }()

    /// Голова наклонена вокруг основания шеи, а тело ещё у прежнего места.
    static func tilted(_ face: CGRect, roll: Double) -> AvatarRig {
        let length = face.height * 0.8, aspect = 640.0 / 480
        let moved = face.offsetBy(dx: -length * sin(roll) / aspect, dy: length * (cos(roll) - 1))
        return AvatarRig(faceRect: moved, roll: roll, slowPose: AvatarRig.Pose(faceRect: face, roll: 0))
    }

    /// Каждая поза рисуется, отличается от спокойной и укладывается в кадр; возвращает картинки поз.
    static func check(_ effect: LoadedEffect) throws -> [String: CGImage] {
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([effect])
        let processor = EffectProcessor()
        var images: [String: CGImage] = [:], bytes: [String: Data] = [:]
        for (name, rig) in poses {
            var frame = VideoFrame(pixelBuffer: try SyntheticFrames.make(width: 640, height: 480) { _, _ in (90, 110, 120) })
            frame.avatarRig = rig
            var best = Double.infinity
            for _ in 0 ..< 10 {
                let started = ProcessInfo.processInfo.systemUptime
                let output = try #require(processor.render(frame, configuration: configuration, to: .hd720))
                best = min(best, ProcessInfo.processInfo.systemUptime - started)
                images[name] = PreviewImage.make(from: output, width: 1280, height: 720, mirrored: false)
            }
            print(String(format: "%@, %@: %.1f мс", effect.effect.name, name, best * 1000))
            #expect(best < FramePipeline.EffectTimes.budget)
            bytes[name] = try #require(images[name]?.dataProvider?.data as Data?)
        }
        for (name, data) in bytes where name != "calm" {
            #expect(data != bytes["calm"], "\(name)")
        }
        return images
    }

    static func save(_ images: [String: CGImage], of name: String, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (pose, image) in images {
            let url = folder.appendingPathComponent("\(name)-\(pose).png")
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    @Test func cat() throws {
        let file = try #require(SpriteAvatarFormat().samples.first).makeFile()
        let images = try Self.check(try Fake.open(file))
        if let folder = Self.folder {
            try Self.save(images, of: "Кот", to: folder.appendingPathComponent("renders"))
        }
    }

    /// Кот симметричен: ни усов, ни уха с одной стороны не потеряно.
    @Test(arguments: [CatSample.Part.ears, .head, .muzzle, .lidClosed])
    func catIsSymmetric(part: CatSample.Part) throws {
        let source = try #require(CGImageSourceCreateWithData(CatSample.png(part) as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = image.width, height = image.height
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let different = (0 ..< width * height).filter { index in
            abs(Int(pixels[index]) - Int(pixels[index / width * width + width - 1 - index % width])) > 60
        }
        #expect(different.count < width * height / 1000)
    }

    /// Рисованная комната и человек с разведёнными руками — шире любого аватара.
    static func room() throws -> VideoFrame {
        let card = try #require(CapturedFrame.testCard()).frame
        let width = card.width, height = card.height
        let gray = CGColorSpaceCreateDeviceGray()
        func draw(_ buffer: CVPixelBuffer, _ space: CGColorSpace, _ info: UInt32, _ body: (CGContext) -> Void) throws {
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: info)
            body(try #require(context))
        }
        func person(_ context: CGContext, skin: CGColor, shirt: CGColor) {
            context.setLineCap(.round)
            context.setStrokeColor(shirt)
            context.setLineWidth(52)
            context.strokeLineSegments(between: [CGPoint(x: 260, y: 120), CGPoint(x: 120, y: 60),
                                                 CGPoint(x: 380, y: 120), CGPoint(x: 520, y: 60)])
            context.setFillColor(shirt)
            context.fillEllipse(in: CGRect(x: 205, y: -140, width: 230, height: 300))
            context.setStrokeColor(skin)
            context.setLineWidth(34)
            context.strokeLineSegments(between: [CGPoint(x: 120, y: 60), CGPoint(x: 95, y: 190),
                                                 CGPoint(x: 520, y: 60), CGPoint(x: 545, y: 190)])
            context.setFillColor(skin)
            context.fillEllipse(in: CGRect(x: 268, y: 140, width: 104, height: 140))
        }
        let mask = try #require(card.personMask)
        try draw(card.pixelBuffer, CGColorSpaceCreateDeviceRGB(),
                 CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) { context in
            context.setFillColor(red: 0.86, green: 0.83, blue: 0.76, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(red: 0.65, green: 0.8, blue: 0.95, alpha: 1)
            context.fill(CGRect(x: 440, y: 190, width: 150, height: 140))
            context.setFillColor(red: 0.45, green: 0.3, blue: 0.2, alpha: 1)
            context.fill(CGRect(x: 30, y: 230, width: 180, height: 14))
            context.fill(CGRect(x: 0, y: 0, width: width, height: 40))
            person(context, skin: CGColor(red: 0.85, green: 0.66, blue: 0.55, alpha: 1),
                   shirt: CGColor(red: 0.13, green: 0.15, blue: 0.22, alpha: 1))
        }
        try draw(mask, gray, CGImageAlphaInfo.none.rawValue) { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            person(context, skin: CGColor(gray: 1, alpha: 1), shirt: CGColor(gray: 1, alpha: 1))
        }
        var frame = VideoFrame(pixelBuffer: card.pixelBuffer, personMask: mask)
        frame.avatarRig = AvatarRig(faceRect: CGRect(x: 280.0 / 640, y: 150.0 / 360, width: 80.0 / 640, height: 95.0 / 360))
        return frame
    }

    /// Фон и приватность вместе с телом аватара — на просмотр глазами.
    @Test(.enabled(if: SpriteAvatarFrameTests.folder != nil, "нужен путь к моделям аватаров"))
    func backgroundsWithBody() throws {
        let folder = try #require(Self.folder), frame = try Self.room()
        let url = folder.appendingPathComponent("sprites/open-peeps.zip")
        let effect = try Fake.open(EffectFile(name: "open-peeps.zip", data: try Data(contentsOf: url)))
        #expect(effect.replacesPerson)
        var images: [String: CGImage] = [:]
        for (name, background, strength, privacy) in [
            ("без-фона", EffectSettings.Background.off, 0.5, EffectSettings.Privacy.off), ("размытие", .blur, 0.5, .off),
            ("размытие-макс", .blur, 1, .off), ("подмена", .replace, 0.5, .off), ("силуэт", .off, 0.5, .silhouette),
            ("силуэт-размытие", .blur, 0.5, .silhouette), ("силуэт-подмена", .replace, 0.5, .silhouette),
            ("стилизация-размытие", .blur, 0.5, .stylized),
        ] {
            var configuration = EffectsConfiguration()
            configuration.settings.background = background
            configuration.settings.blurStrength = strength
            configuration.settings.privacy = privacy
            configuration.customEffects = CustomEffectChain([effect])
            let output = try #require(EffectProcessor().render(frame, configuration: configuration, to: .hd720))
            images[name] = PreviewImage.make(from: output, width: 1280, height: 720, mirrored: false)
        }
        try Self.save(images, of: "фон", to: folder.appendingPathComponent("renders"))
    }

    /// Шейдеры по контуру аватара — на просмотр глазами. Глубина — как у Kinect: человек в 0,9 м, стена в 3 м.
    @Test(.enabled(if: SpriteAvatarFrameTests.folder != nil && LocalShaderCompiler.isSupported, "нужен путь к моделям аватаров"))
    func contoursWithBody() throws {
        let folder = try #require(Self.folder), room = try Self.room()
        let mask = try #require(room.personMask)
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        let row = CVPixelBufferGetBytesPerRow(mask), width = room.width, height = room.height
        let bytes = try #require(CVPixelBufferGetBaseAddress(mask)).assumingMemoryBound(to: UInt8.self)
        let depth = DepthFrame(width: width, height: height, millimeters: (0 ..< width * height).map {
            bytes[$0 / width * row + $0 % width] > 127 ? 900 : 3000
        })
        CVPixelBufferUnlockBaseAddress(mask, .readOnly)
        let shaders = EffectFormatRegistry([ShaderFormat(compiler: LocalShaderCompiler())])
        func shader(_ title: String, _ area: CustomEffect.Area = .frame) throws -> LoadedEffect {
            let sample = try #require(shaders.samples.first { $0.title == title })
            var package = try EffectPackage.open(sample.makeFile(), registry: shaders).package
            package.effect.area = area
            return try package.load(shaders)
        }
        let neon = try shader("Неоновый контур"), newYear = try shader("Новогодний"), fog = try shader("Туман")
        let fogBehind = try shader("Туман", .background), fogOver = try shader("Туман", .person)
        for name in ["open-peeps", "usach"] {
            let url = folder.appendingPathComponent("sprites/\(name).zip")
            let avatar = try Fake.open(EffectFile(name: url.lastPathComponent, data: try Data(contentsOf: url)))
            var images: [String: CGImage] = [:]
            for (title, chain, hasDepth, opacity) in [
                ("неон", [avatar, neon], false, 1.0), ("неон-до-аватара", [neon, avatar], false, 1),
                ("неон-появление", [avatar, neon], false, 0.5), ("неон-человек", [neon], false, 1),
                ("новогодний", [avatar, newYear], false, 1), ("новогодний-до-аватара", [newYear, avatar], false, 1),
                ("новогодний-kinect", [avatar, newYear], true, 1), ("туман", [avatar, fog], true, 1),
                ("туман-фон", [avatar, fogBehind], true, 1), ("туман-человек", [avatar, fogOver], true, 1),
            ] {
                var configuration = EffectsConfiguration()
                configuration.customEffects = CustomEffectChain(chain)
                configuration.sourceHasDepth = hasDepth
                var frame = room
                frame.depth = hasDepth ? depth : nil
                frame.avatarRig?.opacity = opacity
                let output = try #require(EffectProcessor().render(frame, configuration: configuration, to: .hd720))
                images[title] = PreviewImage.make(from: output, width: 1280, height: 720, mirrored: false)
            }
            try Self.save(images, of: "контур-\(name)", to: folder.appendingPathComponent("renders"))
        }
    }

    @Test(.enabled(if: SpriteAvatarFrameTests.folder != nil, "нужен путь к моделям аватаров"))
    func localModels() throws {
        let folder = try #require(Self.folder)
        let sprites = folder.appendingPathComponent("sprites")
        let files = try FileManager.default.contentsOfDirectory(at: sprites, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "zip" }
        #expect(!files.isEmpty)
        for url in files {
            let effect = try Fake.open(EffectFile(name: url.lastPathComponent, data: try Data(contentsOf: url)))
            try Self.save(try Self.check(effect), of: effect.effect.name, to: folder.appendingPathComponent("renders"))
        }
    }
}
