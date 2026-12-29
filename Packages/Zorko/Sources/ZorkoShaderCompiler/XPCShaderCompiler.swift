import Foundation

/// Компиляция в отдельном процессе: сервис в бандле приложения, в песочнице, без сети и чужих файлов.
/// Зависнуть или упасть может только он.
public struct XPCShaderCompiler: ShaderCompiling {
    public static let serviceName = "io.github.nullisone.zorkooko.shadercompiler"

    /// С запасом к времени самого сервиса: первый запрос ещё и запускает процесс.
    private let timeout: TimeInterval
    private let makeConnection: @Sendable () -> NSXPCConnection

    public init() {
        self.init(timeout: ShaderCompilerService.timeout + 3) { NSXPCConnection(serviceName: Self.serviceName) }
    }

    init(timeout: TimeInterval, makeConnection: @escaping @Sendable () -> NSXPCConnection) {
        self.timeout = timeout
        self.makeConnection = makeConnection
    }

    public func compile(_ source: String, installName: String) throws -> Data {
        let answer = Answer()
        let connection = makeConnection()
        connection.remoteObjectInterface = NSXPCInterface(with: ShaderCompilerProtocol.self)
        connection.interruptionHandler = { answer.finish(.failure(.serviceFailed)) }
        connection.invalidationHandler = { answer.finish(.failure(.serviceFailed)) }
        connection.resume()
        defer { connection.invalidate() }
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in answer.finish(.failure(.serviceFailed)) }
        guard let service = proxy as? any ShaderCompilerProtocol else {
            throw ShaderCompileError.serviceFailed
        }
        service.compile(source, installName: installName) { data, code, log in
            answer.finish(Self.result(data, code, log))
        }
        return try answer.wait(timeout).get()
    }
}

// MARK: - Private

private extension XPCShaderCompiler {
    static func result(_ data: Data?, _ code: Int, _ log: String?) -> Result<Data, ShaderCompileError> {
        switch (ShaderReplyCode(rawValue: code), data) {
        case (.compiled, let data?): .success(data)
        case (.rejected, _): .failure(.rejected(log ?? ""))
        case (.timedOut, _): .failure(.timedOut)
        case (.unsupported, _): .failure(.unsupported)
        default: .failure(.serviceFailed)
        }
    }
}

/// Первый ответ из возможных: сервис, обрыв связи или таймаут.
private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var result: Result<Data, ShaderCompileError>?

    func finish(_ result: Result<Data, ShaderCompileError>) {
        lock.withLock {
            guard self.result == nil else {
                return
            }
            self.result = result
            ready.signal()
        }
    }

    func wait(_ timeout: TimeInterval) -> Result<Data, ShaderCompileError> {
        _ = ready.wait(timeout: .now() + timeout)
        return lock.withLock { result ?? .failure(.timedOut) }
    }
}
