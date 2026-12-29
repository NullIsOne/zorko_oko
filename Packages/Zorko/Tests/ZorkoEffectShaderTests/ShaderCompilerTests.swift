import Foundation
import Testing
import ZorkoEffects
@testable import ZorkoEffectShader
@testable import ZorkoShaderCompiler

/// Компилятор, который ничего не компилирует.
private struct FakeCompiler: ShaderCompiling {
    var delay: TimeInterval = 0
    var result: Result<Data, ShaderCompileError> = .success(Data("готово".utf8))

    func compile(_: String, installName _: String) throws -> Data {
        Thread.sleep(forTimeInterval: delay)
        return try result.get()
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func raise() {
        lock.withLock { count += 1 }
    }
}

/// Настоящий XPC, но внутри процесса тестов: сервис из бандла приложения тестам недоступен.
@Suite(.timeLimit(.minutes(1))) struct ShaderCompilerTests {
    private func compile(_ compiler: FakeCompiler, serviceTimeout: TimeInterval = 5, clientTimeout: TimeInterval = 10,
                         terminated: Flag = Flag()) throws -> Data {
        let listener = NSXPCListener.anonymous()
        let service = ShaderCompilerService(compiler: compiler, timeout: serviceTimeout) { terminated.raise() }
        listener.delegate = service
        listener.resume()
        defer { listener.invalidate() }
        let endpoint = Endpoint(value: listener.endpoint)
        let client = XPCShaderCompiler(timeout: clientTimeout) { NSXPCConnection(listenerEndpoint: endpoint.value) }
        return try withExtendedLifetime(service) { try client.compile("текст", installName: "/tmp/a") }
    }

    private struct Endpoint: @unchecked Sendable {
        let value: NSXPCListenerEndpoint
    }

    @Test func passesResultAndErrors() throws {
        #expect(try compile(FakeCompiler()) == Data("готово".utf8))
        for error in [ShaderCompileError.rejected("журнал"), .unsupported, .serviceFailed] {
            #expect(throws: error) {
                try compile(FakeCompiler(result: .failure(error)))
            }
        }
    }

    /// Компиляция зависла: отказ вовремя, процесс сервиса завершается.
    @Test func hangingCompilerIsStopped() async throws {
        let terminated = Flag()
        #expect(throws: ShaderCompileError.timedOut) {
            try compile(FakeCompiler(delay: 3), serviceTimeout: 0.2, terminated: terminated)
        }
        for _ in 0 ..< 200 where terminated.value == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(terminated.value == 1)
    }

    /// Успел вовремя — сервис живёт дальше.
    @Test func fastCompilerKeepsService() async throws {
        let terminated = Flag()
        _ = try compile(FakeCompiler(), serviceTimeout: 0.3, terminated: terminated)
        try await Task.sleep(for: .milliseconds(800))
        #expect(terminated.value == 0)
    }

    /// Сервис совсем не отвечает — приложение не ждёт вечно.
    @Test func silentServiceTimesOut() {
        #expect(throws: ShaderCompileError.timedOut) {
            try compile(FakeCompiler(delay: 2), clientTimeout: 0.2)
        }
    }

    /// Сервиса нет: понятная причина, а не зависание.
    @Test func missingServiceFails() {
        let client = XPCShaderCompiler(timeout: 10) { NSXPCConnection(serviceName: "io.github.nullisone.zorkooko.nothing") }
        #expect(throws: ShaderCompileError.serviceFailed) {
            try client.compile("текст", installName: "/tmp/a")
        }
    }

    /// Причины отказа компилятора доходят до окна.
    @Test func formatExplainsFailures() {
        for (error, text) in [(ShaderCompileError.timedOut, "слишком долго"), (.serviceFailed, "не ответил"),
                              (.unsupported, "не поддерживает"), (.rejected("???"), "не собрался")] {
            let registry = EffectFormatRegistry([ShaderFormat(compiler: FakeCompiler(result: .failure(error)))])
            let failure = #expect(throws: EffectError.self) {
                try registry.importFile(EffectFile(name: "a.metal", data: Data(ShaderSourceTests.body.utf8)))
            }
            #expect(failure?.localizedDescription.contains(text) == true)
        }
    }

    /// Компилятор вернул мусор вместо библиотеки: отказ, а не падение.
    @Test(.enabled(if: LocalShaderCompiler.isSupported, "нужны динамические библиотеки Metal"))
    func garbageLibraryIsRefused() {
        let registry = EffectFormatRegistry([ShaderFormat(compiler: FakeCompiler())])
        #expect(throws: EffectError.invalidContent("Шейдер собрался, но не запускается на этом Mac")) {
            try registry.importFile(EffectFile(name: "a.metal", data: Data(ShaderSourceTests.body.utf8)))
        }
    }
}
