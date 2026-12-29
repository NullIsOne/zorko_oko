import Foundation
import Testing
import ZorkoEffects
@testable import ZorkoEffectShader

@Suite struct ShaderSourceTests {
    static let body = "float4 effect(float2 uv, Frame frame, Parameters p) { return frame.color(uv); }\n"

    func parse(_ text: String) throws -> ShaderSource {
        try ShaderSource(parsing: Data(text.utf8))
    }

    @Test func readsSliders() throws {
        let source = try parse("// @slider amount \"Сила\" 0 1 0.5\n  // @slider shift \"Сдвиг\" -2 2 0\n" + Self.body)
        #expect(source.parameters.map(\.id) == ["amount", "shift"])
        #expect(source.parameters.map(\.title) == ["Сила", "Сдвиг"])
        #expect(source.parameters[1].range == -2 ... 2)
        #expect(source.parameters[0].defaultValue == 0.5)
        #expect(source.capabilities.isEmpty)
    }

    /// Что нужно от источника, видно по коду, а не по комментариям.
    @Test func findsCapabilities() throws {
        #expect(try parse("// frame.depth(uv)\n" + Self.body).capabilities.isEmpty)
        #expect(try parse(Self.body + "float a(Frame f, float2 uv) { return f.mask (uv); }").capabilities == .personMask)
        #expect(try parse(Self.body + "float a(Frame f, float2 uv) { return f.depth(uv); }").capabilities == .depth)
    }

    /// Необязательная глубина не мешает вебке; маска остаётся нужной.
    @Test func depthCanBeOptional() throws {
        let code = Self.body + "float a(Frame f, float2 uv) { return f.depth(uv) + f.mask(uv); }"
        #expect(try parse(code).capabilities == [.depth, .personMask])
        #expect(try parse("// @optional depth\n" + code).capabilities == .personMask)
    }

    @Test(arguments: [
        ("kernel void a() {}", "а не ядро"),
        ("void a(device float *x) {}", "«device»"),
        ("void a(thread void *x) { x = reinterpret_cast<thread void *>(1); }", "«reinterpret_cast»"),
        ("void a(threadgroup int &x) {}", "«threadgroup»"),
        ("atomic_int a;", "«atomic_int»"),
        ("float4 a [[position]];", "атрибуты"),
        ("#define A(x) x##x", "склейка"),
        ("float __a;", "«__a»"),
        ("#include \"/etc/passwd\"", "только <metal_stdlib>"),
        ("#pragma once", "«#pragma» не разрешено"),
        ("#line 5", "«#line» не разрешено"),
        ("float a(constant float *x) { return x[0]; }", "«constant»"),
        // Запрещённое слово, разрезанное переносом строки.
        ("void a(dev\\\nice float *x) {}", "«device»"),
        ("// @slider amount Сила 0 1 0.5", "строка 2: ползунок пишется так"),
        ("// @slider amount \"Сила\" 1 0 0.5", "строка 2: у ползунка неверные пределы"),
        ("// @slider amount \"Сила\" 0 1 5", "строка 2: у ползунка неверные пределы"),
        ("// @optional mask", "строка 2: необязательной бывает только глубина"),
        ("// @slider a \"А\" 0 1 0\n// @slider a \"Б\" 0 1 0", "строка 3: ползунок «a» уже есть"),
    ])
    func rejectsWithReason(text: String, reason: String) {
        let error = #expect(throws: EffectError.self) {
            try parse(Self.body + text)
        }
        #expect(error?.localizedDescription.contains(reason) == true, "\(error?.localizedDescription ?? "")")
    }

    @Test func allowsOrdinaryCode() throws {
        _ = try parse("""
        #include <metal_stdlib>
        using namespace metal;
        #define COUNT 3
        constant float3 colors[COUNT] = { float3(1), float3(0), float3(0.5) };
        constant float scale = 2.0 * 3.0;
        // device, kernel и __имена в комментариях не мешают
        /* threadgroup
           [[position]] */
        void split(float x, thread float &whole) { whole = floor(x); }
        """ + "\n" + Self.body)
    }

    @Test func limits() {
        let sliders = (0 ... 16).map { "// @slider a\($0) \"А\" 0 1 0" }.joined(separator: "\n")
        #expect(throws: EffectError.invalidContent("Шейдер: ползунков 17, можно до 16")) {
            try parse(sliders)
        }
        #expect(throws: EffectError.invalidContent("Шейдер: файл больше 256 КБ")) {
            try parse(String(repeating: " ", count: ShaderSource.maximumBytes + 1))
        }
        #expect(throws: EffectError.invalidContent("Шейдер: это не текст")) {
            try ShaderSource(parsing: Data([0xFF, 0xFE, 0x00]))
        }
    }
}
