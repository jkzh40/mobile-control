import Foundation
import ImageIO
import MobileControlKit
import MobileVision

/// Watches a session's frames and takes a scene each time the screen changes
/// and settles: the newest frame, written as a JPEG and analyzed with Apple
/// Vision when an analyzer is given. A still screen costs nothing: the runner
/// sends no frames, and the gate waits.
///
/// The gate runs on the watcher's thread against the newest frame only, so
/// frames that arrive during an analysis are coalesced, not queued.
public final class ScreenWatcher: @unchecked Sendable {
    public struct Scene: Codable, Sendable {
        public let sequence: Int
        public let orientation: ScreenOrientation
        /// The frame, a JPEG tagged with its orientation.
        public let file: String
        public let analysis: MobileVisionResult?
        public let provenance: Provenance
    }

    /// How the scene came about.
    public struct Provenance: Codable, Sendable {
        /// The frame whose change started the scene.
        public let firstSequence: Int
        /// Frames the gate saw between the first change and the scene.
        public let coalesced: Int
        /// Seconds from the first change to the scene.
        public let waitedSeconds: Double
        /// False when the screen went on changing for the longest wait.
        public let settled: Bool
        public let change: ChangeEvidence?
        public let analysisSeconds: Double?
    }

    /// How often the gate looks at the time when no frame arrives.
    static let tickInterval: TimeInterval = 0.05

    private let directory: URL
    private let analyzer: MobileVisionAnalyzer?
    private let onScene: @Sendable (Scene) throws -> Void
    private let condition = NSCondition()
    private var pending: FrameStream.Frame?
    private var stopped = false
    private var stream: FrameStream?
    private let finished = DispatchSemaphore(value: 0)
    private var gate: ChangeGate
    private var workerFailure: String?

    /// Starts watching. onScene runs on the watcher's thread; the watcher
    /// takes no frame while it runs. An error it throws ends the watch.
    public init(
        session: SessionRecord, request: FrameRequest, thresholds: ChangeGate.Thresholds = .init(),
        analyzer: MobileVisionAnalyzer?, directory: URL, onScene: @escaping @Sendable (Scene) throws -> Void
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        self.analyzer = analyzer
        self.onScene = onScene
        gate = ChangeGate(thresholds: thresholds)
        stream = try FrameStream(session: session, request: request) { [weak self] frame in
            guard let self else { return }
            condition.withLock {
                pending = frame
                condition.signal()
            }
        }
        Thread.detachNewThread { [self] in
            work()
            finished.signal()
        }
    }

    /// Why the watch ended: nil while it runs and after stop.
    public var failure: String? { condition.withLock { workerFailure } ?? stream?.failure }

    public var ended: Bool { stream?.ended ?? true }

    /// Ends the stream and waits for the scene being taken.
    public func stop() {
        stream?.stop()
        condition.withLock {
            stopped = true
            condition.signal()
        }
        finished.wait()
    }

    private func work() {
        var newest: FrameStream.Frame?
        while true {
            let frame: FrameStream.Frame? = condition.withLock {
                if pending == nil, !stopped { _ = condition.wait(until: Date().addingTimeInterval(Self.tickInterval)) }
                defer { pending = nil }
                return pending
            }
            if condition.withLock({ stopped }) { return }
            do {
                let decision: ChangeGate.Decision?
                if let frame {
                    newest = frame
                    decision = gate.frame(try Self.signature(frame), sequence: frame.header.sequence, at: frame.arrival)
                } else {
                    decision = gate.tick(at: ProcessInfo.processInfo.systemUptime)
                }
                // The gate decides on the newest frame it was given.
                if let decision, let newest { try onScene(try scene(newest, decision)) }
            } catch {
                condition.withLock { workerFailure = error.localizedDescription }
                stream?.stop()
                return
            }
            if stream?.ended == true, condition.withLock({ pending == nil }) { return }
        }
    }

    private func scene(_ frame: FrameStream.Frame, _ decision: ChangeGate.Decision) throws -> Scene {
        let file = directory.appending(path: String(format: "scene-%06d.jpg", frame.header.sequence))
        try OrientationTag.jpeg(frame.jpeg, orientation: frame.header.orientation.exifOrientation).write(to: file)
        let started = ProcessInfo.processInfo.systemUptime
        let analysis = try analyzer?.analyze(imageAt: file)
        return Scene(
            sequence: frame.header.sequence, orientation: frame.header.orientation, file: file.path,
            analysis: analysis,
            provenance: Provenance(
                firstSequence: decision.firstSequence, coalesced: decision.coalesced,
                waitedSeconds: decision.waited, settled: decision.settled, change: decision.change,
                analysisSeconds: analysis == nil ? nil : ProcessInfo.processInfo.systemUptime - started))
    }

    /// The frame decoded at an eighth of its size or less, which a JPEG
    /// decoder does without the full image, then drawn at 64 by 64.
    static func signature(_ frame: FrameStream.Frame) throws -> FrameSignature {
        guard let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
            let small = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: FrameSignature.side * 4,
                ] as CFDictionary)
        else { throw MobileControlError.message("cannot decode frame \(frame.header.sequence)") }
        let side = FrameSignature.side
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(small, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return FrameSignature(pixels: pixels, orientation: frame.header.orientation)
    }
}

/// What a wait on the screen ends at.
public enum ScreenExpectation: Sendable {
    /// The first scene that settled.
    case settled
    /// The first scene whose text matches, at minimumScore or above.
    case shows(String, minimumScore: Double)
    /// The first scene whose text no longer matches.
    case gone(String, minimumScore: Double)

    /// The fuzzy text score that counts as a match by default.
    public static let defaultMinimumScore = 0.8

    public init(text: String?, gone: Bool, minimumScore: Double = defaultMinimumScore) throws {
        switch (text, gone) {
        case (nil, true): throw MobileControlError.message("waiting for text to go needs the text")
        case (nil, false): self = .settled
        case (let text?, false): self = .shows(text, minimumScore: minimumScore)
        case (let text?, true): self = .gone(text, minimumScore: minimumScore)
        }
    }

    /// Text needs each scene read.
    public var needsAnalysis: Bool {
        if case .settled = self { return false }
        return true
    }

    func isMet(by scene: ScreenWatcher.Scene) -> Bool {
        switch self {
        case .settled: return scene.provenance.settled
        case .shows(let text, let minimum): return Self.shows(text, minimum, scene)
        case .gone(let text, let minimum): return !Self.shows(text, minimum, scene)
        }
    }

    private static func shows(_ text: String, _ minimum: Double, _ scene: ScreenWatcher.Scene) -> Bool {
        scene.analysis?.elements.contains { element in
            element.label.map { MobileVisionTextMatcher.score(query: text, candidate: $0) >= minimum } ?? false
        } ?? false
    }

    var failure: String {
        switch self {
        case .settled: "settle"
        case .shows(let text, _): "show \(text)"
        case .gone(let text, _): "lose \(text)"
        }
    }
}

extension ScreenWatcher {
    /// The first scene that meets expectation. Throws at timeout.
    public static func wait(
        for expectation: ScreenExpectation, session: SessionRecord, request: FrameRequest,
        thresholds: ChangeGate.Thresholds = .init(), analyzer: MobileVisionAnalyzer, directory: URL,
        timeout: TimeInterval
    ) throws -> Scene {
        let found = Locked<Scene?>(nil)
        let done = DispatchSemaphore(value: 0)
        let watcher = try ScreenWatcher(
            session: session, request: request, thresholds: thresholds,
            analyzer: expectation.needsAnalysis ? analyzer : nil, directory: directory
        ) { scene in
            guard found.get() == nil, expectation.isMet(by: scene) else { return }
            found.set(scene)
            done.signal()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while done.wait(timeout: .now() + 0.1) == .timedOut, Date() < deadline, !watcher.ended {}
        watcher.stop()
        if let scene = found.get() { return scene }
        if let failure = watcher.failure { throw MobileControlError.message(failure) }
        throw MobileControlError.message("the screen did not \(expectation.failure) within \(timeout) s")
    }
}
