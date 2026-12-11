import Foundation
import MobileControlKit
import Network

enum RunnerConnection {
    /// The longest a connection may take to become ready.
    static let connectTimeout: TimeInterval = 10

    /// Whether the runner accepts a connection. False when it refuses one:
    /// it no longer listens. Throws as open does otherwise.
    static func isListening(host: String, port: UInt16) throws -> Bool {
        do {
            try open(host: host, port: port, queue: DispatchQueue(label: "mobile-control.probe")).cancel()
            return true
        } catch is Refused {
            return false
        }
    }

    /// The runner refused the connection.
    struct Refused: LocalizedError {
        let reason: String
        var errorDescription: String? { "cannot reach the runner: \(reason)" }
    }

    /// A connection that is ready, on queue. onFailure sees a failure once it
    /// is ready. Throws when the runner refuses it or does not accept it
    /// within timeout seconds.
    static func open(
        host: String, port: UInt16, queue: DispatchQueue, timeout: TimeInterval = connectTimeout,
        onFailure: @escaping @Sendable (NWError) -> Void = { _ in }
    ) throws -> NWConnection {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw MobileControlError.message("bad port \(port)") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        let state = Locked<(ready: Bool, refused: NWError?)>((false, nil))
        connection.stateUpdateHandler = { update in
            switch update {
            case .ready:
                state.modify { $0.ready = true }
                ready.signal()
            // A refused connection waits for the network to change. The
            // runner is not listening yet, or not any more.
            case .waiting(let error), .failed(let error):
                let wasReady = state.modify { current in
                    if !current.ready, current.refused == nil { current.refused = error }
                    return current.ready
                }
                if wasReady { onFailure(error) } else { ready.signal() }
            default: break
            }
        }
        connection.start(queue: queue)
        guard ready.wait(timeout: .now() + timeout) == .success, state.get().ready else {
            connection.cancel()
            if let refused = state.get().refused { throw Refused(reason: "\(refused)") }
            throw MobileControlError.message("the runner did not accept a connection")
        }
        return connection
    }
}
