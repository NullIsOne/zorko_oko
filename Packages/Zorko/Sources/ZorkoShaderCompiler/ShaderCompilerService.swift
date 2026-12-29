import Foundation

/// Протокол XPC. Ответ: либо библиотека, либо код отказа и журнал компилятора.
@objc protocol ShaderCompilerProtocol {
    func compile(_ source: String, installName: String, reply: @escaping @Sendable (Data?, Int, String?) -> Void)
}

/// Код отказа в ответе XPC.
enum ShaderReplyCode: Int {
    case compiled
    case rejected
    case timedOut
    case unsupported
    case failed
}

/// Сторона сервиса: компилирует присланный текст и больше ничего не умеет. Компиляция зависла — сервис отвечает
/// отказом и завершает свой процесс, следующий запрос поднимет новый.
public final class ShaderCompilerService: NSObject, NSXPCListenerDelegate, ShaderCompilerProtocol, Sendable {
    public static let timeout: TimeInterval = 5

    private let compiler: any ShaderCompiling
    private let timeout: TimeInterval
    private let terminate: @Sendable () -> Void

    public convenience override init() {
        self.init(compiler: LocalShaderCompiler(), timeout: Self.timeout) { exit(EXIT_FAILURE) }
    }

    init(compiler: any ShaderCompiling, timeout: TimeInterval, terminate: @escaping @Sendable () -> Void) {
        self.compiler = compiler
        self.timeout = timeout
        self.terminate = terminate
    }

    public func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ShaderCompilerProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func compile(_ source: String, installName: String, reply: @escaping @Sendable (Data?, Int, String?) -> Void) {
        let answer = Once(reply)
        DispatchQueue.global(qos: .userInitiated).async { [compiler] in
            do {
                answer.send(try compiler.compile(source, installName: installName), .compiled)
            } catch ShaderCompileError.rejected(let log) {
                answer.send(nil, .rejected, log)
            } catch ShaderCompileError.unsupported {
                answer.send(nil, .unsupported)
            } catch {
                answer.send(nil, .failed)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [terminate] in
            guard answer.send(nil, .timedOut) else {
                return
            }
            // Ответ уходит асинхронно: дать ему уйти.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2, execute: terminate)
        }
    }
}

/// Ответить можно один раз: компилятор и таймер соревнуются.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: (@Sendable (Data?, Int, String?) -> Void)?

    init(_ reply: @escaping @Sendable (Data?, Int, String?) -> Void) {
        self.reply = reply
    }

    @discardableResult
    func send(_ data: Data?, _ code: ShaderReplyCode, _ log: String? = nil) -> Bool {
        let reply = lock.withLock {
            defer { self.reply = nil }
            return self.reply
        }
        reply?(data, code.rawValue, log)
        return reply != nil
    }
}
