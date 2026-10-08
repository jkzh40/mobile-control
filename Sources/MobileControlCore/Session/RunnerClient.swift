import Foundation
import MobileControlKit
import Network

/// Sends one request to a session's runner per connection and waits for its
/// response.
public struct RunnerClient: Sendable {
    public let host: String
    public let port: UInt16
    public let token: String

    public init(host: String, port: UInt16, token: String) {
        self.host = host
        self.port = port
        self.token = token
    }

    /// Throws when the runner cannot be reached, closes the connection, or
    /// does not answer within timeout seconds.
    public func send(_ body: Request.Body, timeout: TimeInterval) throws -> Response {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw MobileControlError.message("bad port \(port)") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "mobile-control.client")
        let exchange = Exchange()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: exchange.connected()
            // A refused connection waits for the network to change. The
            // runner is not listening yet, or not any more.
            case .waiting(let error), .failed(let error): exchange.fail("cannot reach the runner: \(error)")
            default: break
            }
        }
        connection.start(queue: queue)
        defer { connection.cancel() }
        guard exchange.waitConnected(timeout: min(timeout, 10)) else {
            throw MobileControlError.message(exchange.failure ?? "the runner did not accept a connection")
        }
        connection.send(
            content: try LineFraming.encode(Request(token: token, body)),
            completion: .contentProcessed { error in if let error { exchange.fail("cannot send: \(error)") } })
        receive(on: connection, into: exchange)
        guard let line = exchange.waitLine(timeout: timeout) else {
            throw MobileControlError.message(exchange.failure ?? "the runner did not answer within \(Int(timeout)) s")
        }
        return try JSONDecoder().decode(Response.self, from: line)
    }

    private func receive(on connection: NWConnection, into exchange: Exchange) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 22) { data, _, complete, error in
            if let data, exchange.append(data) { return }
            if let error {
                exchange.fail("connection failed: \(error)")
            } else if complete {
                exchange.fail("the runner closed the connection")
            } else {
                receive(on: connection, into: exchange)
            }
        }
    }
}

/// The state one request shares with the connection's queue.
private final class Exchange: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private let answered = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var line: Data?
    private var firstFailure: String?

    var failure: String? { lock.withLock { firstFailure } }

    func connected() { ready.signal() }

    func fail(_ message: String) {
        lock.withLock { if firstFailure == nil { firstFailure = message } }
        ready.signal()
        answered.signal()
    }

    /// Appends data. True once a whole line has arrived.
    func append(_ data: Data) -> Bool {
        let done = lock.withLock {
            buffer.append(data)
            line = LineFraming.takeLines(from: &buffer).first
            return line != nil
        }
        if done { answered.signal() }
        return done
    }

    func waitConnected(timeout: TimeInterval) -> Bool {
        ready.wait(timeout: .now() + timeout) == .success && failure == nil
    }

    func waitLine(timeout: TimeInterval) -> Data? {
        guard answered.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { line }
    }
}
