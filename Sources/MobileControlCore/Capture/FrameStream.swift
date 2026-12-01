import Foundation
import MobileControlKit
import Network

/// A session's live frames. The runner streams JPEG captures beside the
/// session's steps.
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

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mobile-control.frames")
    private let condition = NSCondition()
    private let onFrame: @Sendable (Frame) -> Void
    private var decoder = FrameDecoder()
    private var endReason: String?
    private var hasEnded = false
    private var endTime: TimeInterval?

    public init(session: SessionRecord, request: FrameRequest, onFrame: @escaping @Sendable (Frame) -> Void) throws {
        self.onFrame = onFrame
        let owner = Owner()
        connection = try RunnerConnection.open(
            host: session.host, port: session.port, queue: queue,
            onFailure: { owner.stream?.end("the connection failed: \($0)") })
        owner.stream = self
        connection.send(
            content: try LineFraming.encode(Request(token: session.token, .frames(request))), completion: .idempotent)
        receive()
    }

    deinit { connection.cancel() }

    /// Why the stream ended: nil while it runs, and after a count of frames
    /// that all arrived.
    public var failure: String? { condition.withLock { endReason } }

    public var ended: Bool { condition.withLock { hasEnded } }

    /// Seconds since the Mac started, when the stream ended: at its last
    /// byte, at a failure, or at stop.
    public var endedAt: TimeInterval? { condition.withLock { endTime } }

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
                            onFrame(frame)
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
            endTime = ProcessInfo.processInfo.systemUptime
            endReason = reason
            condition.broadcast()
        }
    }

    /// Holds the stream weakly for the connection's handler, so the
    /// connection does not keep the stream alive.
    private final class Owner: @unchecked Sendable {
        weak var stream: FrameStream?
    }
}
