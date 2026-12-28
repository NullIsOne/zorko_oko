import Foundation
import Metal

/// Текст шейдера → готовая библиотека `.metallib`.
public protocol ShaderCompiling: Sendable {
    /// `installName` — путь, по которому библиотека потом будет лежать: Metal ищет её по нему при связывании.
    /// Вызывает не главный поток: ответа можно ждать секунды.
    func compile(_ source: String, installName: String) throws -> Data
}

public enum ShaderCompileError: Error, Equatable {
    /// Ошибки в тексте: журнал компилятора.
    case rejected(String)
    case timedOut
    /// Сервис упал или не запустился.
    case serviceFailed
    /// Этот Mac не умеет динамические библиотеки Metal.
    case unsupported
}

/// Компиляция в своём процессе: так работает сам сервис и тесты. Приложению — только `XPCShaderCompiler`.
public struct LocalShaderCompiler: ShaderCompiling {
    public init() {}

    public static var isSupported: Bool { MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true }

    public func compile(_ source: String, installName: String) throws -> Data {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsDynamicLibraries else {
            throw ShaderCompileError.unsupported
        }
        let options = MTLCompileOptions()
        // Обычную библиотеку, собранную из текста, Metal сохранить не даёт, динамическую — даёт.
        options.libraryType = .dynamic
        options.installName = installName
        let library: MTLDynamicLibrary
        do {
            library = try device.makeDynamicLibrary(library: try device.makeLibrary(source: source, options: options))
        } catch {
            throw ShaderCompileError.rejected(error.localizedDescription)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).metallib")
        defer { try? FileManager.default.removeItem(at: file) }
        try library.serialize(to: file)
        return try Data(contentsOf: file)
    }
}
