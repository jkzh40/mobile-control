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
        let exchange = Exchange()
        let connection = try RunnerConnection.open(
            host: host, port: port, queue: DispatchQueue(label: "mobile-control.client"),
            timeout: min(timeout, RunnerConnection.connectTimeout),
            onFailure: { exchange.fail("connection failed: \($0)") })
        defer { connection.cancel() }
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
    private let answered = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var line: Data?
    private var firstFailure: String?

    var failure: String? { lock.withLock { firstFailure } }

    func fail(_ message: String) {
        lock.withLock { if firstFailure == nil { firstFailure = message } }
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

    func waitLine(timeout: TimeInterval) -> Data? {
        guard answered.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { line }
    }
}
