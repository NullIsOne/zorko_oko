import Foundation

/// Потокобезопасная ячейка для значений из колбэков и подставных часов в тестах.
public final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    public init(_ value: Value) {
        stored = value
    }

    public var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    public func update(_ change: (inout Value) -> Void) {
        lock.withLock { change(&stored) }
    }
}
