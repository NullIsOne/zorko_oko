import Accelerate
import Darwin
import Foundation
import ZorkoEffects

/// Таблица цвета из файла `.cube` (формат Adobe и DaVinci Resolve): 1D — кривая на канал, 3D — куб цвета.
struct CubeFile: Equatable {
    enum Kind: Equatable {
        case curves
        case cube
    }

    static let cubeSizes = 17 ... 65
    static let curveSizes = 2 ... 65_536
    /// Куб 65³ в тексте — около 8 МБ.
    static let maximumBytes = 20 << 20

    var kind: Kind
    /// Точек на сторону куба или в кривой.
    var size: Int
    /// Диапазон входа по каналам.
    var domainMin: [Float] = [0, 0, 0]
    var domainMax: [Float] = [1, 1, 1]
    /// R, G, B подряд; в кубе быстрее всего меняется красный.
    var values: [Float]
}

extension CubeFile {
    /// Разбор файла. Причина отказа — с номером строки.
    init(parsing data: Data) throws {
        guard data.count <= Self.maximumBytes else {
            throw EffectError.tooLarge(limitMegabytes: Self.maximumBytes >> 20)
        }
        var parser = CubeParser()
        // Метка UTF-8 в начале файла (её ставят редакторы Windows) — не часть таблицы.
        var bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        // Ноль в конце останавливает `strtof` на последней строке.
        bytes.append(0)
        try bytes.withUnsafeBytes { try parser.parse($0.bindMemory(to: CChar.self)) }
        self = try parser.file()
    }

    /// Текст `.cube` (встроенные примеры).
    func text(title: String) -> Data {
        var lines = ["TITLE \"\(title)\"", kind == .cube ? "LUT_3D_SIZE \(size)" : "LUT_1D_SIZE \(size)"]
        lines.reserveCapacity(values.count / 3 + 2)
        let posix = Locale(identifier: "en_US_POSIX")
        for index in stride(from: 0, to: values.count, by: 3) {
            lines.append(String(format: "%.5f %.5f %.5f", locale: posix, values[index], values[index + 1], values[index + 2]))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Куб RGBA для Core Image: вход 0…1, значения обрезаны до 0…1. Обычный 3D берётся как есть, кривые и свой
    /// диапазон входа пересчитываются в узлы куба.
    func cube() -> ColorCube {
        switch kind {
        case .cube where domainMin == [0, 0, 0] && domainMax == [1, 1, 1]:
            return ColorCube(dimension: size, rgb: values)
        case .cube:
            return ColorCube(dimension: size, rgb: resampledCube())
        case .curves:
            return ColorCube(dimension: ColorCube.curvesDimension, rgb: curvesCube(ColorCube.curvesDimension))
        }
    }
}

// MARK: - Private

private extension CubeFile {
    /// Место входа `value` (0…1) в таблице канала: соседние точки и доля между ними.
    func position(_ value: Float, channel: Int) -> (lower: Int, upper: Int, fraction: Float) {
        let scaled = (value - domainMin[channel]) / (domainMax[channel] - domainMin[channel]) * Float(size - 1)
        let clamped = min(max(scaled, 0), Float(size - 1))
        let lower = Int(clamped)
        return (lower, min(lower + 1, size - 1), clamped - Float(lower))
    }

    func curvesCube(_ dimension: Int) -> [Float] {
        let curves = (0 ..< 3).map { channel in
            (0 ..< dimension).map { node -> Float in
                let place = position(Float(node) / Float(dimension - 1), channel: channel)
                let low = values[place.lower * 3 + channel], high = values[place.upper * 3 + channel]
                return low + (high - low) * place.fraction
            }
        }
        return ColorCube.nodes(dimension) { red, green, blue in
            (curves[0][red], curves[1][green], curves[2][blue])
        }
    }

    /// Куб со своим диапазоном входа: значения в узлах 0…1 — трилинейно из исходного.
    func resampledCube() -> [Float] {
        let places = (0 ..< 3).map { channel in
            (0 ..< size).map { position(Float($0) / Float(size - 1), channel: channel) }
        }
        return ColorCube.nodes(size) { red, green, blue in
            let r = places[0][red], g = places[1][green], b = places[2][blue]
            var result: [Float] = [0, 0, 0]
            for (blueIndex, blueWeight) in [(b.lower, 1 - b.fraction), (b.upper, b.fraction)] where blueWeight > 0 {
                for (greenIndex, greenWeight) in [(g.lower, 1 - g.fraction), (g.upper, g.fraction)] where greenWeight > 0 {
                    for (redIndex, redWeight) in [(r.lower, 1 - r.fraction), (r.upper, r.fraction)] where redWeight > 0 {
                        let index = ((blueIndex * size + greenIndex) * size + redIndex) * 3
                        let weight = blueWeight * greenWeight * redWeight
                        for channel in 0 ..< 3 {
                            result[channel] += values[index + channel] * weight
                        }
                    }
                }
            }
            return (result[0], result[1], result[2])
        }
    }
}

/// Построчный разбор `.cube`. Числа читает `strtof`: в отладочной сборке строки Swift на 275 тысяч строк куба 65³
/// заняли бы секунды.
private struct CubeParser {
    private var kind: CubeFile.Kind?
    private var size = 0
    private var domainMin: [Float] = [0, 0, 0]
    private var domainMax: [Float] = [1, 1, 1]
    private var values: [Float] = []
    private var expected = 0
    private var line = 0

    mutating func parse(_ text: UnsafeBufferPointer<CChar>) throws {
        guard let start = text.baseAddress else {
            return
        }
        let end = start + (text.count - 1)
        var cursor = start
        while cursor < end {
            line += 1
            let newline = memchr(cursor, 0x0A, end - cursor)?.assumingMemoryBound(to: CChar.self)
            let lineEnd = UnsafePointer(newline) ?? end
            try parseLine(cursor, lineEnd)
            cursor = lineEnd + 1
        }
    }

    func file() throws -> CubeFile {
        guard let kind else {
            throw EffectError.invalidContent("В LUT не указан размер (LUT_3D_SIZE или LUT_1D_SIZE)")
        }
        guard zip(domainMin, domainMax).allSatisfy({ $0 < $1 }) else {
            throw EffectError.invalidContent("В LUT неверный диапазон входа (DOMAIN_MIN и DOMAIN_MAX)")
        }
        guard values.count == expected else {
            throw EffectError.invalidContent("В LUT \(values.count / 3) цветов вместо \(expected / 3)")
        }
        return CubeFile(kind: kind, size: size, domainMin: domainMin, domainMax: domainMax, values: values)
    }
}

// MARK: - Private

private extension CubeParser {
    mutating func parseLine(_ start: UnsafePointer<CChar>, _ end: UnsafePointer<CChar>) throws {
        var first = start
        while first < end, isspace(Int32(UInt8(bitPattern: first.pointee))) != 0 {
            first += 1
        }
        guard first < end, first.pointee != 0x23 else {
            // Пустая строка или комментарий «#».
            return
        }
        // Цифра, точка, плюс или минус — строка таблицы, иначе ключевое слово.
        let isNumber = isdigit(Int32(UInt8(bitPattern: first.pointee))) != 0 || [0x2E, 0x2B, 0x2D].contains(first.pointee)
        if isNumber {
            try parseColor(first, end)
        } else {
            let bytes = UnsafeBufferPointer(start: first, count: end - first).map { UInt8(bitPattern: $0) }
            try parseKeyword(String(bytes: bytes, encoding: .utf8) ?? "")
        }
    }

    mutating func parseColor(_ start: UnsafePointer<CChar>, _ end: UnsafePointer<CChar>) throws {
        guard kind != nil else {
            throw failure("цвета раньше размера таблицы")
        }
        guard values.count < expected else {
            throw EffectError.invalidContent("В LUT больше цветов, чем указано: \(expected / 3)")
        }
        var cursor = start
        for _ in 0 ..< 3 {
            var next: UnsafeMutablePointer<CChar>?
            let value = strtof(cursor, &next)
            // Локаль C: `setlocale` приложение не вызывает. `strtof` пропускает и переводы строк: число за концом
            // строки — это уже следующая строка.
            guard let next, UnsafePointer(next) > cursor, UnsafePointer(next) <= end, value.isFinite else {
                throw failure("нужны три числа")
            }
            values.append(value)
            cursor = UnsafePointer(next)
        }
        while cursor < end, isspace(Int32(UInt8(bitPattern: cursor.pointee))) != 0 {
            cursor += 1
        }
        guard cursor == end || cursor.pointee == 0x23 else {
            throw failure("нужны три числа")
        }
    }

    mutating func parseKeyword(_ text: String) throws {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let numbers = words.dropFirst().compactMap { Float($0) }.filter(\.isFinite)
        switch words.first {
        case "LUT_3D_SIZE":
            try setSize(.cube, numbers, allowed: CubeFile.cubeSizes)
        case "LUT_1D_SIZE":
            try setSize(.curves, numbers, allowed: CubeFile.curveSizes)
        case "DOMAIN_MIN" where numbers.count == 3:
            domainMin = numbers
        case "DOMAIN_MAX" where numbers.count == 3:
            domainMax = numbers
        case "LUT_3D_INPUT_RANGE" where numbers.count == 2, "LUT_1D_INPUT_RANGE" where numbers.count == 2:
            // Вариант DaVinci Resolve: один диапазон на все каналы.
            domainMin = [Float](repeating: numbers[0], count: 3)
            domainMax = [Float](repeating: numbers[1], count: 3)
        case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
            throw failure("неверный диапазон")
        default:
            // TITLE и расширения других программ (LUT_IN_VIDEO_RANGE…) на цвет не влияют; остальное — не .cube.
            guard let word = words.first, word.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_") }) else {
                throw failure("это не похоже на .cube")
            }
        }
    }

    mutating func setSize(_ newKind: CubeFile.Kind, _ numbers: [Float], allowed: ClosedRange<Int>) throws {
        guard kind == nil else {
            throw EffectError.invalidContent("LUT с двумя таблицами сразу (1D и 3D) не поддерживается")
        }
        guard numbers.count == 1, let newSize = Int(exactly: numbers[0]) else {
            throw failure("неверный размер таблицы")
        }
        guard allowed.contains(newSize) else {
            throw EffectError.invalidContent("Размер LUT — \(newSize), а можно от \(allowed.lowerBound) до \(allowed.upperBound)")
        }
        kind = newKind
        size = newSize
        expected = (newKind == .cube ? newSize * newSize * newSize : newSize) * 3
        values.reserveCapacity(expected)
    }

    func failure(_ reason: String) -> EffectError {
        .invalidContent("Строка \(line) в LUT: \(reason)")
    }
}
