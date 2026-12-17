import Foundation
import MobileControlKit

/// Times the screen's response to a touch over the frames around it, all on
/// the device's clock.
public enum ResponseTiming {
    public struct Frame: Sendable {
        /// The device's uptime when the frame's capture finished.
        public let time: Double
        /// The stream's count of captures at this frame, unsent ones included.
        public let capture: Int
        public let captureSeconds: Double
        public let signature: FrameSignature

        public init(time: Double, capture: Int, captureSeconds: Double, signature: FrameSignature) {
            self.time = time
            self.capture = capture
            self.captureSeconds = captureSeconds
            self.signature = signature
        }
    }

    /// The measurement once the screen settled or timeout passed, by now on
    /// the device's clock, or nil while it may still change. frames are in
    /// capture order, and one precedes the touch.
    ///
    /// The response is the first frame after the touch that differs from the
    /// last frame before it. The screen moves at each frame that differs from
    /// the frame before. It settles at the first move followed by quiet
    /// seconds without one, so content that loads later does not count.
    public static func measure(
        _ frames: [Frame], touch: Double, quiet: Double, timeout: Double,
        thresholds: ChangeGate.Thresholds = .init(), at now: Double
    ) -> ResponseMeasurement? {
        guard let before = frames.lastIndex(where: { $0.time <= touch }) else {
            preconditionFailure("a measurement starts with a frame before the touch")
        }
        let seen = frames[...max(before, frames.prefix { $0.time <= now }.endIndex - 1)]
        let timedOut = now - touch >= timeout
        // The rate counts captures from the frame before the touch, so a
        // response in one frame has one too.
        func measurement(_ span: ArraySlice<Frame>?, settled: Double?) -> ResponseMeasurement {
            let rate = span?.last.flatMap { last -> Double? in
                guard last.time > seen[before].time else { return nil }
                return Double(last.capture - seen[before].capture) / (last.time - seen[before].time)
            }
            return ResponseMeasurement(
                response: span?.first.map { $0.time - touch }, settled: settled.map { $0 - touch }, quiet: quiet,
                timeout: timeout, frames: span?.count ?? 0, framesPerSecond: rate,
                captureSeconds: span?.map(\.captureSeconds).max())
        }
        let baseline = seen[before].signature
        guard
            let response = seen[(before + 1)..<seen.endIndex].firstIndex(where: {
                thresholds.counts($0.signature.change(from: baseline))
            })
        else { return timedOut ? measurement(nil, settled: nil) : nil }
        var lastMove = response
        for index in (response + 1)..<seen.endIndex {
            guard thresholds.counts(seen[index].signature.change(from: seen[index - 1].signature)) else { continue }
            if seen[index].time - seen[lastMove].time >= quiet { break }
            lastMove = index
        }
        let settled = seen[lastMove].time
        if settled + quiet <= now, settled - touch <= timeout {
            return measurement(seen[response...lastMove], settled: settled)
        }
        return timedOut ? measurement(seen[response...], settled: nil) : nil
    }
}

/// Follows a session's frames through one step that touches the screen, and
/// times the screen's response to the touch. The stream starts before the
/// step, so a frame before the touch shows the screen the touch changes.
final class ResponseMeter: @unchecked Sendable {
    /// The still time after which the screen counts as settled, as a
    /// watched screen's.
    static let quiet = ChangeGate.Thresholds().settle
    /// The longest a measurement follows the screen after the touch. A
    /// screen that still changes then, such as a spinner, has no settled time.
    static let timeout: TimeInterval = 5
    /// The longest the meter waits for the stream's first frame. The runner
    /// sends one as soon as the stream starts.
    static let firstFrameWait: TimeInterval = 5
    /// How long after its capture a frame is taken to have arrived. Without
    /// it, a moving frame still in flight would be missed, and the screen
    /// would settle early.
    static let transit: TimeInterval = 0.1
    /// How often the meter looks again while the screen may still change.
    static let tickInterval: TimeInterval = 0.05

    private let condition = NSCondition()
    private var frames: [ResponseTiming.Frame] = []
    /// The smallest arrival on the Mac's clock minus capture on the device's:
    /// the clocks' offset plus the quickest transit.
    private var offset = Double.infinity
    private var failure: String?
    private var stream: FrameStream?

    /// Starts the stream and waits for its first frame.
    init(session: SessionRecord) throws {
        stream = try FrameStream(session: session, request: try FrameRequest()) { [weak self] frame in
            self?.take(frame)
        }
        let deadline = Date().addingTimeInterval(Self.firstFrameWait)
        let started = condition.withLock {
            while frames.isEmpty, failure == nil, stream?.ended != true {
                if !condition.wait(until: deadline) { break }
            }
            return !frames.isEmpty
        }
        guard started else {
            let reason = condition.withLock { failure } ?? stream?.failure ?? "no frame within \(Self.firstFrameWait) s"
            stop()
            throw MobileControlError.message("the screen's frames did not start: \(reason)")
        }
    }

    deinit { stream?.stop() }

    func stop() { stream?.stop() }

    /// Follows the frames until the screen settles or the timeout passes
    /// after touch, on the device's clock, then stops the stream.
    func measure(touchedAt touch: Double) throws -> ResponseMeasurement {
        defer { stop() }
        while true {
            let (frames, offset, failure) = condition.withLock { (self.frames, self.offset, self.failure) }
            if let failure { throw MobileControlError.message(failure) }
            if let stream, stream.ended {
                throw MobileControlError.message("the frames stream ended: \(stream.failure ?? "the runner closed it")")
            }
            let now = ProcessInfo.processInfo.systemUptime - offset - Self.transit
            if let measurement = ResponseTiming.measure(
                frames, touch: touch, quiet: Self.quiet, timeout: Self.timeout, at: now)
            {
                return measurement
            }
            Thread.sleep(forTimeInterval: Self.tickInterval)
        }
    }

    private func take(_ frame: FrameStream.Frame) {
        let signature: FrameSignature
        do {
            signature = try ScreenWatcher.signature(frame)
        } catch {
            condition.withLock {
                failure = error.localizedDescription
                condition.broadcast()
            }
            return
        }
        condition.withLock {
            frames.append(
                ResponseTiming.Frame(
                    time: frame.header.time, capture: frame.header.capture,
                    captureSeconds: frame.header.captureSeconds, signature: signature))
            offset = min(offset, frame.arrival - frame.header.time)
            condition.broadcast()
        }
    }
}
