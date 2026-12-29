import Foundation
import ZorkoEffects

/// Текст шейдера пользователя: функция `effect` и ползунки из строк `// @slider`. Описание — `docs/effects-format.md`.
/// Проверка текста — дополнительная защита: функция и так получает только цвет, маску, глубину и числа.
struct ShaderSource: Equatable {
    static let maximumBytes = 256 << 10
    static let maximumParameters = 16
    static let signature = "float4 effect(float2 uv, Frame frame, Parameters p)"
    /// Имя файла в сообщениях компилятора: так ошибки пользователя отличаются от наших строк.
    static let fileName = "effect.metal"

    let text: String
    let parameters: [EffectParameter]
    let capabilities: EffectCapabilities

    init(parsing data: Data) throws {
        guard data.count <= Self.maximumBytes else {
            throw Self.failure("файл больше \(Self.maximumBytes >> 10) КБ")
        }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw Self.failure("это не текст")
        }
        // Ползунки ищутся в самом тексте, остальное — в коде без комментариев.
        self.text = text.replacingOccurrences(of: "\r\n", with: "\n")
        parameters = try Self.sliders(self.text)
        let code = Self.code(self.text)
        try Self.check(code)
        let isDepthOptional = try Self.isDepthOptional(self.text)
        var capabilities: EffectCapabilities = []
        if code.contains(/\.\s*mask\s*\(/) {
            capabilities.insert(.personMask)
        }
        if code.contains(/\.\s*depth\s*\(/), !isDepthOptional {
            capabilities.insert(.depth)
        }
        self.capabilities = capabilities
    }

    /// Полный текст для компилятора: наши типы, функция пользователя и вход для нашего ядра.
    var program: String {
        let fields = parameters.map { "    float \($0.id);" }.joined(separator: "\n")
        let values = parameters.indices.map { "    p.\(parameters[$0].id) = values[\($0)];" }.joined(separator: "\n")
        return """
        \(ShaderLibrary.types)
        struct Parameters {
        \(fields)
        };
        \(ShaderLibrary.loopGuard)
        #line 1 "\(Self.fileName)"
        \(text)
        #line 1 "zorko"
        \(ShaderLibrary.entry) {
            Parameters p;
        \(values)
            return effect(uv, frame, p);
        }

        """
    }

    /// Журнал компилятора → причина для окна: первая ошибка в тексте пользователя с номером строки.
    static func reason(_ log: String) -> String {
        if let match = log.firstMatch(of: /effect\.metal:(\d+):\d+: error: ([^\n]+)/) {
            return "Шейдер не собрался, строка \(match.1): \(match.2)"
        }
        if log.contains("zorko:") {
            return "В шейдере нужна функция \(signature)"
        }
        return "Шейдер не собрался"
    }
}

// MARK: - Private

private extension ShaderSource {
    /// Что нельзя в тексте и почему.
    static var forbidden: [(Regex<Substring>, String)] {
        [
            (/\b(?:kernel|vertex|fragment)\b/, "нужна обычная функция \(signature), а не ядро"),
            (/\b(?:device|threadgroup|threadgroup_imageblock|ray_data|object_data)\b/, "чужая память недоступна"),
            (/\batomic\w*/, "атомарные операции недоступны"),
            (/\b(?:reinterpret_cast|asm|_Pragma)\b/, "такие приёмы не разрешены"),
            (/\bdo\b/, "такой цикл не разрешён, есть for и while"),
            (/\b(?i:zorko)\w*/, "имена на «zorko» заняты"),
            (/\w*__\w*/, "имена с «__» не разрешены"),
            (/\[\[|<:|%:|##/, "атрибуты и склейка имён не разрешены"),
        ]
    }

    static let directives: Set<Substring> = ["define", "undef", "if", "ifdef", "ifndef", "else", "elif", "endif", "include"]

    static func failure(_ reason: String) -> EffectError {
        .invalidContent("Шейдер: \(reason)")
    }

    static func check(_ code: String) throws {
        for (pattern, reason) in forbidden {
            if let match = code.firstMatch(of: pattern) {
                throw failure("«\(match.output)» — \(reason)")
            }
        }
        for match in code.matches(of: /(?m)^[ \t]*#[ \t]*(\w*)(.*)$/) {
            guard directives.contains(match.1) else {
                throw failure("«#\(match.1)» не разрешено")
            }
            if ["define", "undef"].contains(match.1), match.2.contains(/^\s*(?:for|while)\b/) {
                throw failure("«for» и «while» переопределять нельзя")
            }
            if match.1 == "include", !["<metal_stdlib>", "<simd/simd.h>"].contains(match.2.trimmingCharacters(in: .whitespaces)) {
                throw failure("подключать можно только <metal_stdlib>")
            }
        }
        try checkRecursion(code)
        // `constant` — только для своих постоянных: указатель читал бы чужую память.
        let constants = code.matches(of: /\bconstant\b/).count
        let declarations = code.matches(of: /\bconstant\s+\w+\s+\w+\s*(?:\[[^\]]*\]\s*)*=/).count
        guard constants == declarations else {
            throw failure("«constant» годится только для постоянных: constant float3 name = …")
        }
    }

    /// Рекурсию Metal собирает, а счётчик витков её не видит. Функция не может вызвать себя, а без объявлений заранее —
    /// и по кругу через другую.
    static func checkRecursion(_ code: String) throws {
        let code = code.replacing(/(?m)^[ \t]*#.*$/, with: "")
        if let match = topLevel(code).firstMatch(of: /(?:^|[;}])\s*[\w<>,\s&*]+\s(\w+)\s*\([^()=]*\)\s*;/) {
            throw failure("функция «\(match.1)» объявлена заранее, а нужна сразу с телом")
        }
        let statements: Set<Substring> = ["if", "for", "while", "switch"]
        for match in code.matches(of: /\b(\w+)\s*\([^(){};]*\)\s*(?:const\s*)?\{/) where !statements.contains(match.1) {
            let body = block(code[match.range.upperBound...])
            if body.matches(of: /\b(\w+)\s*\(/).contains(where: { $0.1 == match.1 }) {
                throw failure("функция «\(match.1)» вызывает себя, рекурсия не разрешена. Одноимённой функции дайте другое имя")
            }
        }
    }

    /// Код без содержимого фигурных скобок.
    static func topLevel(_ code: String) -> String {
        var depth = 0
        return String(code.filter { character in
            depth -= character == "}" ? 1 : 0
            defer { depth += character == "{" ? 1 : 0 }
            return depth <= 0
        })
    }

    /// Текст до скобки, которая закрывает уже открытую.
    static func block(_ text: Substring) -> Substring {
        var depth = 1
        for index in text.indices {
            depth += text[index] == "{" ? 1 : text[index] == "}" ? -1 : 0
            if depth == 0 {
                return text[..<index]
            }
        }
        return text
    }

    /// Код без комментариев; перенос строки обратной чертой склеен — иначе он прятал бы запрещённое слово.
    static func code(_ text: String) -> String {
        text.replacing(/\\[ \t]*\n/, with: "")
            .replacing(/(?s)\/\*.*?\*\/|\/\/[^\n]*/, with: " ")
    }

    /// `// @optional depth`: без глубины шейдер тоже работает (`frame.depth` даёт 0), поэтому вебка ему подходит.
    static func isDepthOptional(_ text: String) throws -> Bool {
        var isOptional = false
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains(/^\s*\/\/\s*@optional\b/) {
            guard line.contains(/@optional\s+depth\s*$/) else {
                throw failure("строка \(index + 1): необязательной бывает только глубина: // @optional depth")
            }
            isOptional = true
        }
        return isOptional
    }

    /// `// @slider имя "Название" от до по_умолчанию`.
    static func sliders(_ text: String) throws -> [EffectParameter] {
        var sliders: [EffectParameter] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard line.contains(/^\s*\/\/\s*@slider\b/) else {
                continue
            }
            let place = "строка \(index + 1)"
            guard let match = line.wholeMatch(
                of: /\s*\/\/\s*@slider\s+([A-Za-z][A-Za-z0-9]*)\s+"([^"]{1,40})"\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s*/
            ), let low = Double(match.3), let high = Double(match.4), let standard = Double(match.5) else {
                throw failure("\(place): ползунок пишется так: // @slider amount \"Сила\" 0 1 0.5")
            }
            guard low < high, (low ... high).contains(standard) else {
                throw failure("\(place): у ползунка неверные пределы")
            }
            guard !sliders.contains(where: { $0.id == match.1 }) else {
                throw failure("\(place): ползунок «\(match.1)» уже есть")
            }
            sliders.append(EffectParameter(id: String(match.1), title: String(match.2), range: low ... high, defaultValue: standard))
        }
        guard sliders.count <= maximumParameters else {
            throw failure("ползунков \(sliders.count), можно до \(maximumParameters)")
        }
        return sliders
    }
}
