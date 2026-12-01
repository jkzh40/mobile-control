import Foundation
import MobileControlKit
import Network

/// A session's live frames. The runner streams JPEG captures beside the
/// session's steps, and the stream keeps the newest one. A consumer that
/// falls behind skips to the newest frame instead of reading a queue.
///
/// onFrame sees every frame, on the stream's queue, in order. It must return
/// quickly: the stream reads no more bytes while it runs.
public final class FrameStream: @unchecked Sendable {
    public struct Frame: Sendable {
        public let header: FrameHeader
        public let jpeg: Data
        /// Seconds since the Mac started, when the frame's last byte arrived.
        public let arrival: TimeInterval
    }

    /// How long the runner may take to accept the connection.
    static let connectTimeout: TimeInterval = 10

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mobile-control.frames")
    private let condition = NSCondition()
    private let onFrame: (@Sendable (Frame) -> Void)?
    private var decoder = FrameDecoder()
    private var newest: Frame?
    private var endReason: String?
    private var hasEnded = false

    /// Connects to the session's runner and asks it for frames. Throws when
    /// the runner does not accept the connection.
    public init(session: SessionRecord, request: FrameRequest, onFrame: (@Sendable (Frame) -> Void)? = nil) throws {
        guard let port = NWEndpoint.Port(rawValue: session.port) else {
            throw MobileControlError.message("bad port \(session.port)")
        }
        self.onFrame = onFrame
        connection = NWConnection(host: NWEndpoint.Host(session.host), port: port, using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        let refused = Locked<String?>(nil)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: ready.signal()
            // A refused connection waits for the network to change. The
            // runner is not listening yet, or not any more.
            case .waiting(let error), .failed(let error):
                refused.set("cannot reach the runner: \(error)")
                ready.signal()
                self?.end("the connection failed: \(error)")
            default: break
            }
        }
        connection.start(queue: queue)
        guard ready.wait(timeout: .now() + Self.connectTimeout) == .success, refused.get() == nil else {
            connection.cancel()
            throw MobileControlError.message(refused.get() ?? "the runner did not accept a frames connection")
        }
        connection.send(
            content: try LineFraming.encode(Request(token: session.token, .frames(request))), completion: .idempotent)
        receive()
    }

    deinit { connection.cancel() }

    /// The newest frame, at once.
    public var latest: Frame? { condition.withLock { newest } }

    /// Why the stream ended: nil while it runs, and after a count of frames
    /// that all arrived.
    public var failure: String? { condition.withLock { endReason } }

    public var ended: Bool { condition.withLock { hasEnded } }

    /// The newest frame once its sequence is above sequence. Nil at timeout,
    /// or when the stream ends first.
    public func waitForFrame(after sequence: Int, timeout: TimeInterval) -> Frame? {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while (newest?.header.sequence ?? 0) <= sequence {
            if hasEnded || !condition.wait(until: deadline) { return nil }
        }
        return newest
    }

    /// Waits until the stream ends. False at timeout.
    public func waitUntilEnded(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !hasEnded {
            if !condition.wait(until: deadline) { return false }
        }
        return true
    }

    /// Closes the connection, which ends the runner's stream.
    public func stop() {
        connection.cancel()
        end(nil)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for item in try decoder.feed(data) {
                        switch item {
                        case .frame(let header, let jpeg):
                            let frame = Frame(
                                header: header, jpeg: jpeg,
                                arrival: ProcessInfo.processInfo.systemUptime)
                            onFrame?(frame)
                            condition.withLock {
                                newest = frame
                                condition.broadcast()
                            }
                        case .failed(let message): end("the runner ended the stream: \(message)")
                        }
                    }
                } catch {
                    connection.cancel()
                    end(error.localizedDescription)
                    return
                }
            }
            if let error {
                end("the connection failed: \(error)")
            } else if complete {
                end(nil)
            } else {
                receive()
            }
        }
    }

    private func end(_ reason: String?) {
        condition.withLock {
            guard !hasEnded else { return }
            hasEnded = true
            endReason = reason
            condition.broadcast()
        }
    }
}

/// A value shared between a connection's queue and the thread that waits on it.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    public init(_ value: Value) { self.value = value }
    public func get() -> Value { lock.withLock { value } }
    public func set(_ newValue: Value) { lock.withLock { value = newValue } }
    public func modify<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
}
