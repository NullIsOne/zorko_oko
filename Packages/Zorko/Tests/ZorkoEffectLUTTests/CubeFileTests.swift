import Foundation
import Testing
import ZorkoEffects
@testable import ZorkoEffectLUT

/// Текст `.cube` 3D из функции цвета.
func cubeText(_ size: Int, header: String = "", _ color: (Float, Float, Float) -> (Float, Float, Float) = { ($0, $1, $2) }) -> String {
    let last = Float(size - 1)
    let values = ColorCube.nodes(size) { color(Float($0) / last, Float($1) / last, Float($2) / last) }
    let lines = stride(from: 0, to: values.count, by: 3).map { "\(values[$0]) \(values[$0 + 1]) \(values[$0 + 2])" }
    return "LUT_3D_SIZE \(size)\n\(header)" + lines.joined(separator: "\n")
}

@Suite struct CubeFileTests {
    func parse(_ text: String) throws -> CubeFile {
        try CubeFile(parsing: Data(text.utf8))
    }

    func reason(_ text: String) -> String? {
        do {
            _ = try parse(text)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Комментарии, заголовок, пустые строки, переводы строк Windows, метка UTF-8, чужие ключевые слова.
    @Test func parsesDecoratedCube() throws {
        let text = "\u{FEFF}# комментарий\nTITLE \"Мой LUT\"\n\nLUT_IN_VIDEO_RANGE\n" + cubeText(17)
        let file = try parse(text.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(file.kind == .cube)
        #expect(file.size == 17)
        #expect(file.values.count == 17 * 17 * 17 * 3)
        // Красный меняется быстрее всего.
        #expect(Array(file.values[0 ..< 6]) == [0, 0, 0, 1.0 / 16, 0, 0])
    }

    /// Самый большой куб готовится за разумное время и в отладочной сборке: 275 тысяч строк не разбираются
    /// строками Swift. Предел с запасом — на случай загруженной машины.
    @Test func parsesLargestCube() throws {
        let count = 65 * 65 * 65
        let data = Data(("LUT_3D_SIZE 65\n" + String(repeating: "0.25 0.5 0.75\n", count: count)).utf8)
        let started = ProcessInfo.processInfo.systemUptime
        let file = try CubeFile(parsing: data)
        let parsed = ProcessInfo.processInfo.systemUptime
        let cube = file.cube()
        let ready = ProcessInfo.processInfo.systemUptime
        let strength = cube.data(strength: 0.5)
        let mixed = ProcessInfo.processInfo.systemUptime
        print(String(format: "LUT 65³: разбор %.2f с, куб %.2f с, сила %.4f с", parsed - started, ready - parsed, mixed - ready))
        #expect(file.values.count == count * 3)
        #expect(Array(cube.rgba.suffix(4)) == [0.25, 0.5, 0.75, 1])
        #expect(strength.count == count * 16)
        #expect(ready - started < 5)
    }

    /// Текст `.cube`, который пишем сами, читается обратно.
    @Test func textRoundTrip() throws {
        let file = LUTSample.warmEvening.file()
        let parsed = try CubeFile(parsing: file.text(title: "Вечер"))
        #expect(parsed.size == file.size)
        #expect(zip(parsed.values, file.values).allSatisfy { abs($0 - $1) < 0.00002 })
    }

    @Test func parsesCurvesAndDomain() throws {
        let file = try parse("LUT_1D_SIZE 3\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n0 0 0\n.5 0.5 5e-1\n1 1 1\n")
        #expect(file.kind == .curves)
        #expect(file.domainMax == [2, 2, 2])
        // Вход 1 — середина диапазона 0…2, то есть 0,5.
        let cube = file.cube()
        #expect(cube.dimension == ColorCube.curvesDimension)
        #expect(cube.rgba.suffix(4).elementsEqual([0.5, 0.5, 0.5, 1]))
    }

    /// Свой диапазон 3D: вход 0…1 — нижняя половина таблицы 0…2.
    @Test func resamplesCubeDomain() throws {
        let cube = try parse(cubeText(17, header: "DOMAIN_MAX 2 2 2\n")).cube()
        #expect(cube.dimension == 17)
        #expect(cube.rgba.suffix(4).elementsEqual([0.5, 0.5, 0.5, 1]))
        let resolve = try parse(cubeText(17, header: "LUT_3D_INPUT_RANGE 0.0 2.0\n")).cube()
        #expect(resolve == cube)
    }

    /// Значения вне 0…1 обрезаются.
    @Test func clampsValues() throws {
        let cube = try parse(cubeText(17) { ($0 * 3 - 1, $1, $2) }).cube()
        #expect(cube.rgba.allSatisfy { (0 ... 1).contains($0) })
    }

    @Test(arguments: [
        ("", "не указан размер"),
        ("0 0 0", "Строка 1"),
        ("LUT_3D_SIZE 16", "от 17 до 65"),
        ("LUT_3D_SIZE 66", "от 17 до 65"),
        ("LUT_3D_SIZE много", "неверный размер"),
        ("LUT_1D_SIZE 1", "от 2 до 65536"),
        ("LUT_1D_SIZE 2\n0 0 0", "1 цветов вместо 2"),
        ("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n1 1 1", "больше цветов"),
        ("LUT_1D_SIZE 2\n0 0\n1 1 1", "Строка 2"),
        ("LUT_1D_SIZE 2\n0 0 0 0\n1 1 1", "Строка 2"),
        ("LUT_1D_SIZE 2\n0 0 x\n1 1 1", "Строка 2"),
        ("LUT_1D_SIZE 2\n0 0 1e99\n1 1 1", "Строка 2"),
        ("LUT_1D_SIZE 2\nLUT_3D_SIZE 17", "двумя таблицами"),
        ("LUT_1D_SIZE 2\nDOMAIN_MIN 1 1 1\n0 0 0\n1 1 1", "диапазон"),
        ("LUT_1D_SIZE 2\nDOMAIN_MAX 1 1", "Строка 2"),
        ("<html>привет</html>", "не похоже на .cube"),
    ])
    func rejectsBrokenFiles(text: String, expected: String) throws {
        let reason = try #require(reason(text))
        #expect(reason.contains(expected), "\(reason)")
    }

    @Test func rejectsBinaryAndHugeFiles() {
        #expect(throws: EffectError.self) {
            try CubeFile(parsing: Data((0 ..< 1000).map { UInt8($0 % 256) }))
        }
        #expect(throws: EffectError.tooLarge(limitMegabytes: 20)) {
            try CubeFile(parsing: Data(count: CubeFile.maximumBytes + 1))
        }
    }

    @Test func strengthMixesWithIdentity() throws {
        let cube = try parse(cubeText(17) { (1 - $0, 1 - $1, 1 - $2) }).cube()
        func first(_ strength: Double) -> Float {
            cube.data(strength: strength).withUnsafeBytes { $0.load(as: Float.self) }
        }
        #expect(first(1) == 1)
        #expect(first(0) == 0)
        #expect(abs(first(0.25) - 0.25) < 0.0001)
    }

    /// Примеры проходят обычный импорт и меняют цвет.
    @Test func samplesImport() throws {
        let registry = EffectFormatRegistry([LUTFormat()])
        #expect(registry.samples.count == 3)
        for sample in registry.samples {
            let (package, loaded) = try EffectPackage.open(sample.makeFile(), registry: registry)
            #expect(package.effect.name == sample.title)
            #expect(loaded.parameters.map(\.id) == ["strength"])
        }
        for sample in LUTSample.allCases {
            let cube = sample.file().cube()
            #expect(cube.data(strength: 1) != cube.data(strength: 0))
        }
    }
}
