import Foundation
import MobileControlKit
import Network

/// A request line, and how to answer it on the connection it came from.
/// reply returns once the connection has taken the response.
struct Incoming: Sendable {
    let line: Data
    let reply: @Sendable (Data) -> Void
}

/// Accepts TCP connections and hands their lines to one consumer thread, in
/// arrival order. The listener and its connections run on their own queue, so
/// the consumer can block the main thread, where XCUITest runs.
final class CommandServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "mobile-control.server")
    private let lock = NSLock()
    private let available = DispatchSemaphore(value: 0)
    private var pending: [Incoming] = []

    init(port: UInt16) throws {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw RunnerError("port \(port) is not valid") }
        listener = try NWListener(using: .tcp, on: port)
    }

    /// Returns once the listener is ready, or throws when it fails.
    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        let failure = Locked<NWError?>(nil)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error):
                failure.set(error)
                ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        ready.wait()
        if let error = failure.get() { throw RunnerError("cannot listen: \(error)") }
    }

    func stop() { listener.cancel() }

    /// The next request line, or nil when none arrives within timeout seconds.
    func next(timeout: TimeInterval) -> Incoming? {
        guard available.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { pending.removeFirst() }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            for line in LineFraming.takeLines(from: &buffer) {
                let incoming = Incoming(line: line) { response in
                    let sent = DispatchSemaphore(value: 0)
                    connection.send(content: response, completion: .contentProcessed { _ in sent.signal() })
                    sent.wait()
                }
                lock.withLock { pending.append(incoming) }
                available.signal()
            }
            if complete || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffer: buffer)
            }
        }
    }
}

/// A value shared between the listener's queue and the thread that waits on it.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
}

struct RunnerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
