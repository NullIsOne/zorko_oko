import Compression
import Foundation
import zlib

/// Небольшой zip в памяти для `.zorkoeffect`: в системе нет API для zip, а чужие архивы нужно проверять до
/// распаковки. Файлы — без сжатия или deflate; шифрование, zip64 и многотомные архивы не поддерживаются.
package enum ZipArchive {
    package struct Entry: Equatable {
        package var path: String
        package var data: Data

        package init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    /// `limit` — предел суммы распакованных файлов, байт: проверяется по оглавлению, до распаковки.
    /// Папки и служебные файлы macOS пропускаются.
    package static func read(_ archive: Data, limit: Int, maximumEntries: Int = 256) throws -> [Entry] {
        let reader = ZipReader(data: archive)
        let headers = try reader.headers(maximumEntries: maximumEntries)
        var total = 0
        for header in headers {
            total += header.size
            guard total <= limit else {
                throw EffectError.tooLarge(limitMegabytes: limit >> 20)
            }
        }
        return try headers.map { Entry(path: $0.path, data: try reader.contents(of: $0)) }
    }

    package static func write(_ entries: [Entry]) throws -> Data {
        var archive = Data(), directory = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let packed = deflated(entry.data)
            let body = packed ?? entry.data
            guard name.count <= Int(UInt16.max), entry.data.count < Int(UInt32.max), archive.count < Int(UInt32.max) else {
                throw EffectError.damagedPackage
            }
            // Общая часть заголовков: версия, UTF-8 в именах, метод, дата 1.1.1980, контрольная сумма, размеры.
            var common = Data()
            common.append(uint16: 20)
            common.append(uint16: 0x0800)
            common.append(uint16: packed == nil ? 0 : 8)
            common.append(uint16: 0)
            common.append(uint16: 0x21)
            common.append(uint32: checksum(entry.data))
            common.append(uint32: body.count)
            common.append(uint32: entry.data.count)
            common.append(uint16: name.count)
            common.append(uint16: 0)

            directory.append(uint32: ZipReader.directorySignature)
            directory.append(uint16: 20)
            directory.append(common)
            // Комментарий, том, внутренние и внешние атрибуты.
            directory.append(Data(count: 10))
            directory.append(uint32: archive.count)
            directory.append(name)

            archive.append(uint32: ZipReader.fileSignature)
            archive.append(common)
            archive.append(name)
            archive.append(body)
        }
        let directoryOffset = archive.count
        archive.append(directory)
        archive.append(uint32: ZipReader.endSignature)
        archive.append(Data(count: 4))
        archive.append(uint16: entries.count)
        archive.append(uint16: entries.count)
        archive.append(uint32: directory.count)
        archive.append(uint32: directoryOffset)
        archive.append(uint16: 0)
        return archive
    }

    static func checksum(_ data: Data) -> Int {
        data.withUnsafeBytes { bytes in
            Int(crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count)))
        }
    }
}

// MARK: - Private

private extension ZipArchive {
    /// Сжатые данные (deflate без заголовка zlib) или nil, если сжатие не помогает.
    static func deflated(_ data: Data) -> Data? {
        guard data.count > 64 else {
            return nil
        }
        var packed = Data(count: data.count)
        let count = packed.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                guard let destination = output.bindMemory(to: UInt8.self).baseAddress,
                      let source = input.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_encode_buffer(destination, output.count, source, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return count > 0 ? packed.prefix(count) : nil
    }
}

/// Чтение оглавления и файлов: каждое чтение проверяет границы, испорченный архив — ошибка, а не падение.
private struct ZipReader {
    static let fileSignature = 0x0403_4B50
    static let directorySignature = 0x0201_4B50
    static let endSignature = 0x0605_4B50

    struct Header {
        var path: String
        var method: Int
        var checksum: Int
        var packedSize: Int
        var size: Int
        var offset: Int
    }

    let data: Data

    func headers(maximumEntries: Int) throws -> [Header] {
        let end = try endOffset()
        let count = try uint16(end + 10)
        var offset = try uint32(end + 16)
        guard count <= maximumEntries else {
            throw EffectError.damagedPackage
        }
        var headers: [Header] = []
        for _ in 0 ..< count {
            guard try uint32(offset) == Self.directorySignature else {
                throw EffectError.damagedPackage
            }
            let nameLength = try uint16(offset + 28)
            let nameData = try slice(offset + 46, nameLength)
            guard let path = String(data: nameData, encoding: .utf8) else {
                throw EffectError.damagedPackage
            }
            // Бит 0 — шифрование.
            guard try uint16(offset + 8) & 1 == 0 else {
                throw EffectError.damagedPackage
            }
            // Символическая ссылка (права Unix в старших битах внешних атрибутов).
            guard try (uint32(offset + 38) >> 16) & 0xF000 != 0xA000 else {
                throw EffectError.unsafePath(path)
            }
            let header = Header(path: path, method: try uint16(offset + 10), checksum: try uint32(offset + 16),
                                packedSize: try uint32(offset + 20), size: try uint32(offset + 24),
                                offset: try uint32(offset + 42))
            if !Self.isIgnored(path) {
                headers.append(header)
            }
            offset += 46 + nameLength + (try uint16(offset + 30)) + (try uint16(offset + 32))
        }
        return headers
    }

    func contents(of header: Header) throws -> Data {
        guard try uint32(header.offset) == Self.fileSignature else {
            throw EffectError.damagedPackage
        }
        let start = header.offset + 30 + (try uint16(header.offset + 26)) + (try uint16(header.offset + 28))
        let packed = try slice(start, header.packedSize)
        let contents: Data = switch header.method {
        case 0: packed
        case 8: Self.inflated(packed, size: header.size)
        default: throw EffectError.damagedPackage
        }
        guard contents.count == header.size, ZipArchive.checksum(contents) == header.checksum else {
            throw EffectError.damagedPackage
        }
        return contents
    }
}

// MARK: - Private

private extension ZipReader {
    /// Папки, `__MACOSX` и `.DS_Store` — их добавляет Finder.
    static func isIgnored(_ path: String) -> Bool {
        path.hasSuffix("/") || path.hasPrefix("__MACOSX/") || path.split(separator: "/").last == ".DS_Store"
    }

    /// Не больше `size` + 1 байта: лишний байт выдаёт архив, который врёт о размере.
    static func inflated(_ packed: Data, size: Int) -> Data {
        var output = Data(count: size + 1)
        let count = output.withUnsafeMutableBytes { output in
            packed.withUnsafeBytes { input in
                guard let destination = output.bindMemory(to: UInt8.self).baseAddress,
                      let source = input.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(destination, output.count, source, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(count)
    }

    /// Конец оглавления: последние 22 байта, перед которыми может быть комментарий до 64 КБ.
    func endOffset() throws -> Int {
        let last = data.count - 22
        guard last >= 0 else {
            throw EffectError.damagedPackage
        }
        for offset in stride(from: last, through: max(0, last - Int(UInt16.max)), by: -1) {
            if try uint32(offset) == Self.endSignature {
                return offset
            }
        }
        throw EffectError.damagedPackage
    }

    func slice(_ offset: Int, _ count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset <= data.count, count <= data.count - offset else {
            throw EffectError.damagedPackage
        }
        return data.subdata(in: data.startIndex + offset ..< data.startIndex + offset + count)
    }

    func uint16(_ offset: Int) throws -> Int {
        Int(try integer(offset, as: UInt16.self))
    }

    func uint32(_ offset: Int) throws -> Int {
        Int(try integer(offset, as: UInt32.self))
    }

    func integer<T: FixedWidthInteger>(_ offset: Int, as _: T.Type) throws -> T {
        guard offset >= 0, offset <= data.count - MemoryLayout<T>.size else {
            throw EffectError.damagedPackage
        }
        return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}

private extension Data {
    mutating func append(uint16 value: Int) {
        Swift.withUnsafeBytes(of: UInt16(truncatingIfNeeded: value).littleEndian) { append(contentsOf: $0) }
    }

    mutating func append(uint32 value: Int) {
        Swift.withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian) { append(contentsOf: $0) }
    }
}
