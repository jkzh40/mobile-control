import Foundation
import MobileControlKit
import Network

/// Streams JPEG captures on frames connections, each from its own thread,
/// beside the steps on the main thread.
///
/// A stream captures at most the request's rate. Each capture overlaps the
/// send of the frame before it, and one frame is in flight, so a slow network
/// slows the stream instead of queueing frames. A capture identical to the
/// previous frame, in the same orientation, is not sent.
final class FrameStreamer: @unchecked Sendable {
    private let screen: ScreenCapture
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(screen: ScreenCapture) { self.screen = screen }

    /// Whether a stream runs. A running stream keeps the session from its idle timeout.
    var isStreaming: Bool { lock.withLock { !connections.isEmpty } }

    /// Streams on connection, whose request line the server has read.
    func serve(_ request: FrameRequest, on connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        lock.withLock { connections[key] = connection }
        let closed = Locked(false)
        watchClose(connection, closed)
        Thread.detachNewThread { [self] in
            stream(request, to: connection, closed: closed)
            lock.withLock { connections[key] = nil }
        }
    }

    /// Ends every stream, when the session stops.
    func stopAll() {
        lock.withLock {
            for connection in connections.values { connection.cancel() }
        }
    }

    /// A frames client sends nothing after its request, so a receive that
    /// completes means the client closed the connection.
    private func watchClose(_ connection: NWConnection, _ closed: Locked<Bool>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, complete, error in
            if complete || error != nil {
                closed.set(true)
            } else {
                self?.watchClose(connection, closed)
            }
        }
    }

    private func stream(_ request: FrameRequest, to connection: NWConnection, closed: Locked<Bool>) {
        let interval = 1 / request.framesPerSecond
        // Created at 0 and signalled once: a semaphore released below its
        // starting value traps, and a wait below may time out.
        let inFlight = DispatchSemaphore(value: 0)
        inFlight.signal()
        var due = ProcessInfo.processInfo.systemUptime
        var previous: (data: Data, orientation: ScreenOrientation)?
        var sent = 0
        var captures = 0
        var failure: String?
        while !closed.get(), request.count.map({ sent < $0 }) ?? true, failure == nil {
            autoreleasepool {
                let now = ProcessInfo.processInfo.systemUptime
                if due > now { Thread.sleep(forTimeInterval: due - now) }
                due = max(due, ProcessInfo.processInfo.systemUptime) + interval
                do {
                    let image = try screen.capture(.jpeg(quality: request.quality))
                    captures += 1
                    // The orientation can change after the pixels stop changing.
                    guard image.data != previous?.data || image.orientation != previous?.orientation else { return }
                    previous = (image.data, image.orientation)
                    sent += 1
                    let header = FrameHeader(
                        sequence: sent, capture: captures, byteCount: image.data.count, time: image.time,
                        captureSeconds: image.seconds,
                        orientation: image.orientation, scale: screen.scale)
                    let line = try LineFraming.encode(FrameEvent(frame: header))
                    inFlight.wait()
                    connection.batch {
                        connection.send(content: line, completion: .idempotent)
                        connection.send(
                            content: image.data,
                            completion: .contentProcessed { error in
                                if error != nil { closed.set(true) }
                                inFlight.signal()
                            })
                    }
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
        // A connection that failed may not complete its sends.
        _ = inFlight.wait(timeout: .now() + Self.flushTimeout)
        let last = failure.flatMap { try? LineFraming.encode(FrameEvent(error: $0)) }
        let flushed = DispatchSemaphore(value: 0)
        connection.send(
            content: last, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in flushed.signal() })
        _ = flushed.wait(timeout: .now() + Self.flushTimeout)
        connection.cancel()
    }

    /// How long the end of a stream waits for its last bytes to leave.
    static let flushTimeout: DispatchTimeInterval = .seconds(5)
}
