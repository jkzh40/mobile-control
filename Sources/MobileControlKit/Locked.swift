import Foundation

/// A value shared between a queue and the thread that waits on it.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    public init(_ value: Value) { self.value = value }
    public func get() -> Value { lock.withLock { value } }
    public func set(_ newValue: Value) { lock.withLock { value = newValue } }
    public func modify<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
}
