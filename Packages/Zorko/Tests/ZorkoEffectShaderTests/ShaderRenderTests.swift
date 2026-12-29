import CoreImage
import CoreVideo
import Foundation
import Testing
import ZorkoCore
import ZorkoEffects
import ZorkoProcessing
import ZorkoShaderCompiler
import ZorkoTestSupport
@testable import ZorkoEffectShader

/// Шейдеры на настоящем пути кадра — через `EffectProcessor`; компиляция — в процессе тестов.
@Suite(.serialized, .enabled(if: LocalShaderCompiler.isSupported, "нужны динамические библиотеки Metal"))
struct ShaderRenderTests {
    let processor = EffectProcessor()
    let registry = EffectFormatRegistry([ShaderFormat(compiler: LocalShaderCompiler())])

    func effect(_ body: String, _ parameters: [String: Double] = [:], header: String = "") throws -> LoadedEffect {
        let text = header + "\nfloat4 effect(float2 uv, Frame frame, Parameters p) { \(body) }\n"
        var package = try EffectPackage.open(EffectFile(name: "a.metal", data: Data(text.utf8)), registry: registry).package
        if case .format(var reference) = package.effect.content {
            reference.parameters = parameters
            package.effect.content = .format(reference)
        }
        return try package.load(registry)
    }

    /// Кадр: красный растёт слева направо, зелёный — сверху вниз.
    func gradient(width: Int = 256, height: Int = 144) throws -> CVPixelBuffer {
        try SyntheticFrames.make(width: width, height: height) { x, y in
            (UInt8(x * 255 / (width - 1)), UInt8(y * 255 / (height - 1)), 50)
        }
    }

    func configuration(_ effect: LoadedEffect, hasDepth: Bool = false) -> EffectsConfiguration {
        var configuration = EffectsConfiguration()
        configuration.customEffects = CustomEffectChain([effect])
        configuration.sourceHasDepth = hasDepth
        return configuration
    }

    func expect(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int, _ color: [UInt8], tolerance: Int = 2,
                sourceLocation: SourceLocation = #_sourceLocation) throws {
        let pixel = try SyntheticFrames.pixel(buffer, x, y)
        #expect(zip(pixel, color).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }, "(\(x), \(y)): \(pixel), а не \(color)",
                sourceLocation: sourceLocation)
    }

    /// Шейдер, который возвращает кадр, ничего не меняет: ни цвет, ни стороны.
    @Test func identityKeepsFrame() throws {
        let source = try gradient()
        let loaded = try effect("return frame.color(uv);")
        let out = try #require(processor.process(VideoFrame(pixelBuffer: source), configuration: configuration(loaded)))
        for (x, y) in [(0, 0), (255, 0), (0, 143), (255, 143), (100, 30)] {
            try expect(out, x, y, try SyntheticFrames.pixel(source, x, y), tolerance: 1)
        }
    }

    /// Ползунки: значение по умолчанию, своё и за пределами.
    @Test func slidersReachShader() throws {
        let header = "// @slider red \"Красный\" 0 1 0.2\n// @slider green \"Зелёный\" 0 1 0.4"
        let source = VideoFrame(pixelBuffer: try gradient())
        for (parameters, color) in [([:], [51, 102, 0]), (["green": 1], [51, 255, 0]), (["red": 9], [255, 102, 0])]
            as [([String: Double], [UInt8])] {
            let loaded = try effect("return float4(p.red, p.green, 0, 1);", parameters, header: header)
            #expect(loaded.parameters.map(\.title) == ["Красный", "Зелёный"])
            try expect(try #require(processor.process(source, configuration: configuration(loaded))), 10, 10, color)
        }
    }

    /// Кадр 4:3 обрезается до 16:9: `uv` и `size` — от видимой части, y сверху.
    @Test func coordinatesFollowVisibleFrame() throws {
        let source = VideoFrame(pixelBuffer: try gradient(width: 640, height: 480))
        let loaded = try effect("return float4(uv, frame.size.y / 720.0, 1);")
        let out = try #require(processor.render(source, configuration: configuration(loaded), to: .hd720))
        try expect(out, 20, 20, [4, 7, 128], tolerance: 3)
        try expect(out, 1260, 700, [251, 248, 128], tolerance: 3)
    }

    /// Маска: без неё эффект недоступен источнику, с ней виден человек.
    @Test func maskReachesShader() throws {
        var mask = Mask8(width: 256, height: 144)
        for y in 0 ..< 72 {
            for x in 0 ..< 256 {
                mask.bytes[y * 256 + x] = 255
            }
        }
        let loaded = try effect("return float4(float3(frame.mask(uv)), 1);")
        #expect(loaded.capabilities == .personMask)
        let frame = VideoFrame(pixelBuffer: try gradient(), personMask: mask.pixelBuffer())
        let out = try #require(processor.process(frame, configuration: configuration(loaded)))
        try expect(out, 128, 20, [255, 255, 255])
        try expect(out, 128, 120, [0, 0, 0])
    }

    /// Глубина — в метрах; на вебке эффект недоступен и кадр прежний.
    @Test func depthReachesShader() throws {
        let loaded = try effect("return float4(float3(frame.depth(uv) / 4.0), 1);")
        #expect(loaded.capabilities == .depth)
        let millimeters = (0 ..< 64 * 36).map { UInt16($0 % 64 < 32 ? 1000 : 3000) }
        let frame = VideoFrame(pixelBuffer: try gradient(), depth: DepthFrame(width: 64, height: 36, millimeters: millimeters))
        let out = try #require(processor.process(frame, configuration: configuration(loaded, hasDepth: true)))
        try expect(out, 20, 70, [64, 64, 64])
        try expect(out, 230, 70, [191, 191, 191])
        let webcam = configuration(loaded)
        #expect(webcam.customEffects.active(available: webcam.availableCapabilities).isEmpty)
        #expect(loaded.capabilities.missingReason?.contains("Kinect") == true)
    }

    /// Ошибки в тексте: номер строки пользователя; нет функции или не та сигнатура — подсказка.
    @Test func compileErrorsAreReadable() {
        func reason(_ text: String) -> String {
            let error = #expect(throws: EffectError.self) {
                try registry.importFile(EffectFile(name: "a.metal", data: Data(text.utf8)))
            }
            return error?.localizedDescription ?? ""
        }
        #expect(reason("// раз\nfloat4 effect(float2 uv, Frame frame, Parameters p) {\n    return nothing(uv);\n}")
            .hasPrefix("Шейдер не собрался, строка 3: "))
        for text in ["float4 other(float2 uv) { return 1; }", "float4 effect(float2 uv) { return 1; }"] {
            #expect(reason(text) == "В шейдере нужна функция \(ShaderSource.signature)")
        }
    }

    /// Два шейдера подряд не путаются: у каждого своя библиотека.
    @Test func shadersDoNotMix() throws {
        let red = try effect("return float4(1, 0, 0, 1);")
        let swap = try effect("return frame.color(uv).gbra;")
        var both = configuration(red)
        both.customEffects.effects.append(swap)
        let out = try #require(processor.process(VideoFrame(pixelBuffer: try gradient()), configuration: both))
        try expect(out, 100, 100, [0, 0, 255])
    }

    /// Длинный цикл обрывается, обычные работают как написаны: `break`, `continue`, вложенные и `if` без скобок.
    @Test func loopsAreCut() throws {
        let loaded = try effect("""
            int a = 0, b = 0, c = 0;
            for (int i = 0; i < 5000; ++i) a++;
            while (b < 3000) { b++; if (b == 2) continue; }
            for (int i = 0; i < 10; ++i) { if (i == 5) break; for (int k = 0; k < 3; ++k) c++; }
            if (uv.x > 9.0) for (;;) a++; else c++;
            return float4(a == 1024 ? 1 : 0, b == 1024 ? 1 : 0, c == 16 ? 1 : 0, 1);
            """)
        let out = try #require(processor.process(VideoFrame(pixelBuffer: try gradient()), configuration: configuration(loaded)))
        try expect(out, 10, 10, [255, 255, 255])
    }

    /// Не прошёл пробу — не загружается: ни в библиотеку, ни в звонок. Предел подставной, GPU не нагружается.
    @Test func trialRefusesOnLoad() throws {
        let format = ShaderFormat(compiler: LocalShaderCompiler(), trial: ShaderTrial(limit: 0))
        let error = #expect(throws: EffectError.self) {
            try format.load(["shader": Data(ShaderSample.fog.source.utf8)])
        }
        #expect(error?.localizedDescription.hasPrefix("Слишком медленный") == true)
    }

    /// Кадр больше проверенного — снова проба; не прошёл — кадр прежний, эффект отказал.
    @Test func largerFrameIsProvenAgain() throws {
        let content = try sampleRenderer(.fog)
        let stage = ShaderStage(renderer: content.renderer, trial: ShaderTrial(limit: 0), parameters: content.parameters, values: [1, 1])
        func apply(_ width: CGFloat, _ height: CGFloat) -> Bool {
            let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            return stage.apply(to: EffectFrame(image: image)) !== image
        }
        #expect(apply(1280, 720))
        #expect(apply(640, 480))
        #expect(stage.failure == nil)
        #expect(!apply(1920, 1080))
        #expect(stage.failure != nil)
    }

    /// GPU не ответил вовремя — кадра нет, и этот шейдер больше не запускается.
    @Test func hungShaderIsNotRunAgain() throws {
        let source = try ShaderSource(parsing: Data(ShaderSample.fog.source.utf8))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zorko-\(UUID().uuidString).metallib")
        let library = try LocalShaderCompiler().compile(source.program, installName: url.path)
        let renderer = try ShaderRenderer(library: library, at: url, hangLimit: 0)
        for _ in 0 ..< 2 {
            #expect(throws: EffectError.invalidContent("Шейдер завис: GPU не ответил вовремя")) {
                try renderer.render(EffectFrame(image: Self.gray), values: [1, 1], time: 0)
            }
        }
    }

    /// Экспорт в `.zorkoeffect` и обратно.
    @Test func survivesExport() throws {
        let sample = try #require(registry.samples.first)
        let package = try EffectPackage.open(sample.makeFile(), registry: registry).package
        let file = EffectFile(name: "x.zorkoeffect", data: try package.archive())
        #expect(try EffectPackage.open(file, registry: registry).package == package)
    }

    /// Слишком медленный на подставном времени: кадр прежний, об отказе сказано один раз, повторное включение — с нуля.
    @Test func slowShaderIsSwitchedOff() throws {
        let renderer = try renderer("float4 effect(float2 uv, Frame frame, Parameters p) { return float4(1); }")
        let format = StubFormat(stage: { ShaderStage(renderer: renderer, values: []) })
        let slow = EffectFormatRegistry([format])
        let loaded = try EffectPackage.open(EffectFile(name: "a.stub", data: Data("x".utf8)), registry: slow).loaded
        let failures = Failures()
        processor.onEffectFailure = { failures.add($0, $1) }
        let source = VideoFrame(pixelBuffer: try gradient())
        try expect(try #require(processor.process(source, configuration: configuration(loaded))), 0, 0, [255, 255, 255])
        (format.last.value as? ShaderStage)?.budget.fail(.tooSlow(milliseconds: 20, limit: 8))
        for _ in 0 ..< 3 {
            try expect(try #require(processor.process(source, configuration: configuration(loaded))), 0, 0, [0, 0, 50])
        }
        #expect(failures.all == [.tooSlow(milliseconds: 20, limit: 8)])
        let again = loaded.restarted()
        #expect(again.failure == nil)
        try expect(try #require(processor.process(source, configuration: configuration(again))), 0, 0, [255, 255, 255])
    }

    /// «Новогодний»: снег за человеком, шапка на верхнем крае, лампочки на контуре; с глубиной снег и перед человеком.
    @Test func newYearSample() throws {
        let sample = try sampleRenderer(.newYear)
        #expect(sample.capabilities == .personMask)
        let values = Dictionary(uniqueKeysWithValues: zip(sample.parameters.map(\.id), sample.parameters.indices))
        func render(_ changes: [String: Float], depth: DepthFrame? = nil, time: TimeInterval = 5) throws -> CVPixelBuffer {
            var numbers = sample.parameters.map { Float($0.defaultValue) }
            for (id, value) in changes {
                numbers[try #require(values[id])] = value
            }
            let frame = EffectFrame(image: Self.gray, mask: Self.person, depth: depth)
            return try pixels(try sample.renderer.render(frame, values: numbers, time: time).image)
        }
        /// Сколько точек области не серые.
        func changed(_ buffer: CVPixelBuffer, _ xs: Range<Int>, _ ys: Range<Int>) throws -> Int {
            var count = 0
            for y in stride(from: ys.lowerBound, to: ys.upperBound, by: 3) {
                for x in stride(from: xs.lowerBound, to: xs.upperBound, by: 3)
                    where try SyntheticFrames.pixel(buffer, x, y).contains(where: { abs(Int($0) - 128) > 20 }) {
                    count += 1
                }
            }
            return count
        }
        // Человек — столбец x 440…840 от y 300 вниз; его середина далеко от контура и от шапки.
        let inside = (500 ..< 780, 380 ..< 720), wall = (0 ..< 380, 0 ..< 720), side = (425 ..< 455, 400 ..< 700)

        let webcam = try render(["density": 1])
        #expect(try changed(webcam, inside.0, inside.1) == 0)
        #expect(try changed(webcam, wall.0, wall.1) > 50)
        #expect(try SyntheticFrames.pixel(webcam, 640, 304).allSatisfy { $0 > 180 })
        #expect(try changed(webcam, side.0, side.1) > 20)

        let near = DepthFrame(width: 64, height: 36, millimeters: Array(repeating: 1500, count: 64 * 36))
        #expect(try changed(try render(["density": 1], depth: near), inside.0, inside.1) > 10)

        let off = try render(["density": 0, "glow": 0])
        #expect(try changed(off, 0 ..< 1280, 0 ..< 720) == 0)

        // Без мигания лампочки не меняются со временем, с миганием — меняются.
        func bulbs(_ blink: Float, _ time: TimeInterval) throws -> Int {
            try changed(try render(["density": 0, "blink": blink], time: time), side.0, side.1)
        }
        #expect(try bulbs(0, 5) == bulbs(0, 5.7))
        #expect(try bulbs(1, 5) != bulbs(1, 5.5))
    }

    /// Неон обводит аватар с телом, а не человека; погас аватар — снова человека. Порядок в цепочке не важен.
    @Test(arguments: [true, false])
    func neonFollowsAvatar(avatarFirst: Bool) throws {
        let sample = try #require(ShaderFormat(compiler: LocalShaderCompiler()).samples.first { $0.id.hasSuffix("neon") })
        let neon = try EffectPackage.open(sample.makeFile(), registry: registry).loaded
        let block = EffectFile(name: "a.block", data: Data())
        let avatar = try EffectPackage.open(block, registry: EffectFormatRegistry([BlockAvatarFormat()])).loaded
        // Человек — слева, x 200…500; аватар — справа, x 768…1024, y снизу 180…540.
        let person = CIImage(color: .white).cropped(to: CGRect(x: 200, y: 0, width: 300, height: 400))
            .composited(over: CIImage(color: .black).cropped(to: Self.gray.extent))
        var frame = EffectFrame(image: Self.gray, mask: person)
        func glow(opacity: Double) throws -> (person: Int, avatar: Int) {
            frame.avatarRig = AvatarRig(faceRect: CGRect(x: 0.6, y: 0.25, width: 0.2, height: 0.5), opacity: opacity)
            let chain = CustomEffectChain(avatarFirst ? [avatar, neon] : [neon, avatar])
            let out = try pixels(chain.apply(to: frame, available: [.personMask, .avatarRig]))
            // Насколько точка рядом с краем, снаружи, ярче серой — по всем каналам вместе: цвет свечения бежит.
            func added(_ x: Int) throws -> Int { try SyntheticFrames.pixel(out, x, 500).reduce(-3 * 128) { $0 + Int($1) } }
            return (try added(505), try added(1028))
        }
        let shown = try glow(opacity: 1), hidden = try glow(opacity: 0), half = try glow(opacity: 0.5)
        #expect(shown.avatar > 200 && abs(shown.person) <= 6)
        #expect(hidden.person > 200 && abs(hidden.avatar) <= 6)
        // Посередине перехода светятся оба. Сам плавный переход маски проверяет AvatarSilhouetteTests.
        #expect(half.person > 50 && half.avatar > 50)
        #expect(neon.failure == nil)
    }

    /// Камера глубины аватара не видит: шейдер получает в его силуэте расстояние до человека, рядом — настоящее.
    @Test func depthFollowsAvatar() throws {
        let body = "return float4(float3(frame.depth(uv) / 4.0), 1.0);"
        let render = try renderer("float4 effect(float2 uv, Frame frame, Parameters p) { \(body) }")
        let depth = DepthFrame(width: 64, height: 36, millimeters: (0 ..< 64 * 36).map { $0 % 64 < 32 ? 3200 : 0 })
        var frame = EffectFrame(image: Self.gray, mask: Self.person, depth: depth)
        func expectDepth(_ values: [UInt8]) throws {
            let out = try pixels(try render.render(frame, values: [], time: 0).image)
            for (x, value) in zip([100, 540, 740, 1200], values) {
                try expect(out, x, 600, [value, value, value])
            }
        }
        try expectDepth([204, 204, 0, 0])
        frame.replacement = AvatarReplacement(opacity: 1, distance: 1)
        try expectDepth([204, 64, 64, 0])
        frame.replacement?.opacity = 0.5
        try expectDepth([204, 134, 0, 0])
    }

    /// Примеры укладываются в бюджет эффекта (лучший проход: чужая нагрузка только прибавляет).
    @Test(arguments: ShaderSample.allCases)
    func samplesFitBudget(sample: ShaderSample) throws {
        let content = try sampleRenderer(sample)
        let depth = DepthFrame(width: 640, height: 480, millimeters: Array(repeating: 2000, count: 640 * 480))
        let frame = EffectFrame(image: Self.gray, mask: Self.person, depth: depth)
        let values = content.parameters.map { Float($0.defaultValue) }
        let best = try (0 ..< 30).map { try content.renderer.render(frame, values: values, time: Double($0)).time }.min() ?? .infinity
        print(String(format: "Шейдер «%@» 1280×720: %.2f мс GPU", sample.title, best * 1000))
        #expect(best < 0.002)
    }

    /// Серый кадр 1280×720 и маска: человек — прямоугольник от нижнего края (у Core Image y снизу).
    private static let gray = CIImage(color: CIColor(red: 128 / 255, green: 128 / 255, blue: 128 / 255))
        .cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))
    private static let person = CIImage(color: .white).cropped(to: CGRect(x: 440, y: 0, width: 400, height: 420))
        .composited(over: CIImage(color: .black).cropped(to: gray.extent))

    private func pixels(_ image: CIImage) throws -> CVPixelBuffer {
        let buffer = try gradient(width: 1280, height: 720)
        CIContext(options: [.workingColorSpace: NSNull()]).render(image, to: buffer, bounds: image.extent, colorSpace: nil)
        return buffer
    }

    private func sampleRenderer(_ sample: ShaderSample) throws -> ShaderContent {
        let content = try ShaderFormat(compiler: LocalShaderCompiler()).load(["shader": Data(sample.source.utf8)])
        return try #require(content as? ShaderContent)
    }

    private func renderer(_ text: String) throws -> ShaderRenderer {
        let content = try ShaderFormat(compiler: LocalShaderCompiler()).load(["shader": Data(text.utf8)])
        return try #require(content as? ShaderContent).renderer
    }
}

/// Аватар с телом — белый прямоугольник на месте лица.
private struct BlockAvatarFormat: AvatarFormat {
    struct Renderer: AvatarRenderer {
        let hasBody = true

        func render(_ rig: AvatarRig, size: CGSize) -> CIImage? {
            CIImage(color: .white).cropped(to: rig.faceRect.applying(CGAffineTransform(scaleX: size.width, y: size.height)))
        }
    }

    let id = "test.block"
    let version = 1
    let title = "Прямоугольник"
    let importTypes = ["block"]

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["model": file]
    }

    func makeRenderer(_: [String: Data]) throws -> any AvatarRenderer {
        Renderer()
    }
}

/// Отказы, о которых сообщил обработчик.
private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [EffectError] = []

    var all: [EffectError] { lock.withLock { errors } }

    func add(_: UUID, _ error: EffectError) {
        lock.withLock { errors.append(error) }
    }
}

/// Последний шаг, который сделал формат.
private final class LastStage: @unchecked Sendable {
    var value: (any EffectStage)?
}

/// Формат с шагом, до которого тест может дотянуться.
private struct StubFormat: EffectFormat {
    struct Content: EffectContent {
        let make: @Sendable () -> any EffectStage
        let last: LastStage

        func stage(parameters _: [String: Double]) -> any EffectStage {
            let stage = make()
            last.value = stage
            return stage
        }
    }

    let id = "test.stub"
    let version = 1
    let title = "Заготовка"
    let importTypes = ["stub"]
    let stage: @Sendable () -> any EffectStage
    let last = LastStage()

    func resources(from file: EffectFile) throws -> [String: EffectFile] {
        ["stub": file]
    }

    func load(_: [String: Data]) throws -> any EffectContent {
        Content(make: stage, last: last)
    }
}
