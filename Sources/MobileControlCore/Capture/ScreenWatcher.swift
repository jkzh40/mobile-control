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
    /// How often the gate looks at the time when no frame arrives.
    static let tickInterval: TimeInterval = 0.05

    private let directory: URL
    private let analyzer: MobileVisionAnalyzer?
    private let hiding: Hiding?
    private let onScene: @Sendable (ScreenScene) throws -> Void
    private let condition = NSCondition()
    private var pending: FrameStream.Frame?
    private var stopped = false
    private var stream: FrameStream?
    private let finished = DispatchSemaphore(value: 0)
    private var gate: ChangeGate
    private var workerFailure: String?
    private var received = 0
    private var superseded = 0
    private let started = ProcessInfo.processInfo.systemUptime

    /// Covers what a scene must not show, given the scene's upright JPEG and
    /// its pixels per point, before the scene is written and analyzed.
    public typealias Hiding = @Sendable (_ jpeg: Data, _ scale: Double) throws -> Data

    /// Starts watching. onScene and hiding run on the watcher's thread; the
    /// watcher takes no frame while they run. An error either throws ends the
    /// watch.
    public init(
        session: SessionRecord, request: FrameRequest, thresholds: ChangeGate.Thresholds = .init(),
        analyzer: MobileVisionAnalyzer?, directory: URL, hiding: Hiding? = nil,
        onScene: @escaping @Sendable (ScreenScene) throws -> Void
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        self.analyzer = analyzer
        self.hiding = hiding
        self.onScene = onScene
        gate = ChangeGate(thresholds: thresholds)
        stream = try FrameStream(session: session, request: request) { [weak self] frame in
            guard let self else { return }
            condition.withLock {
                received += 1
                if pending != nil { superseded += 1 }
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

    var ended: Bool { stream?.ended ?? true }

    /// Watches until done is signalled, timeout passes or the stream ends,
    /// then stops. failure tells why a watch ended early.
    public func run(until done: DispatchSemaphore, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while done.wait(timeout: .now() + 0.1) == .timedOut, Date() < deadline, !ended {}
        stop()
    }

    /// Ends the stream and waits for the scene being taken.
    func stop() {
        stream?.stop()
        condition.withLock {
            stopped = true
            condition.signal()
        }
        finished.wait()
    }

    /// Read it after run, once the gate is idle.
    public var totals: WatchTotals {
        condition.withLock {
            WatchTotals(
                received: received, superseded: superseded, unchanged: gate.unchanged, scenes: gate.decisions,
                seconds: ProcessInfo.processInfo.systemUptime - started)
        }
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

    private func scene(_ frame: FrameStream.Frame, _ decision: ChangeGate.Decision) throws -> ScreenScene {
        let file = directory.appending(path: String(format: "scene-%06d.jpg", frame.header.sequence))
        var jpeg = try OrientationTag.jpeg(frame.jpeg, orientation: frame.header.orientation.exifOrientation)
        if let hiding { jpeg = try hiding(jpeg, frame.header.scale) }
        try jpeg.write(to: file)
        let started = ProcessInfo.processInfo.systemUptime
        let analysis = try analyzer?.analyze(imageAt: file)
        return ScreenScene(
            sequence: frame.header.sequence, time: frame.arrival - self.started, orientation: frame.header.orientation,
            file: file.path,
            analysis: analysis,
            provenance: ScreenScene.Provenance(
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
enum ScreenExpectation: Sendable {
    /// The first scene that settled.
    case settled
    /// The first scene whose text matches, at minimumScore or above.
    case shows(String, minimumScore: Double)
    /// The first scene whose text no longer matches.
    case gone(String, minimumScore: Double)

    init(_ wait: ScreenWait) throws {
        switch (wait.text, wait.gone) {
        case (nil, true): throw MobileControlError.message("waiting for text to go needs the text")
        case (nil, false): self = .settled
        case (let text?, false): self = .shows(text, minimumScore: wait.minimumScore)
        case (let text?, true): self = .gone(text, minimumScore: wait.minimumScore)
        }
    }

    /// Text needs each scene read.
    var needsAnalysis: Bool {
        if case .settled = self { return false }
        return true
    }

    func isMet(by scene: ScreenScene) -> Bool {
        switch self {
        case .settled: return scene.provenance.settled
        case .shows(let text, let minimum): return Self.shows(text, minimum, scene)
        case .gone(let text, let minimum): return !Self.shows(text, minimum, scene)
        }
    }

    private static func shows(_ text: String, _ minimum: Double, _ scene: ScreenScene) -> Bool {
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
    /// Throws when the stream or onScene failed, with the totals in the message.
    public static func watch(
        session: SessionRecord, request: FrameRequest, thresholds: ChangeGate.Thresholds = .init(),
        analyzer: MobileVisionAnalyzer?, directory: URL, seconds: TimeInterval, scenes limit: Int?,
        onScene: @escaping @Sendable (ScreenScene) throws -> Void
    ) throws -> WatchTotals {
        let taken = Locked(0)
        let done = DispatchSemaphore(value: 0)
        let watcher = try ScreenWatcher(
            session: session, request: request, thresholds: thresholds, analyzer: analyzer, directory: directory
        ) { scene in
            try onScene(scene)
            if taken.modify({ count in
                count += 1
                return count
            }) == limit {
                done.signal()
            }
        }
        watcher.run(until: done, timeout: seconds)
        let totals = watcher.totals
        if let failure = watcher.failure { throw MobileControlError.message("\(failure) (\(totals))") }
        return totals
    }

    /// The first scene that meets expectation. Throws at timeout.
    static func wait(
        for expectation: ScreenExpectation, session: SessionRecord, request: FrameRequest,
        thresholds: ChangeGate.Thresholds = .init(), analyzer: MobileVisionAnalyzer, directory: URL,
        timeout: TimeInterval, hiding: Hiding? = nil
    ) throws -> ScreenScene {
        let found = Locked<ScreenScene?>(nil)
        let done = DispatchSemaphore(value: 0)
        let watcher = try ScreenWatcher(
            session: session, request: request, thresholds: thresholds,
            analyzer: expectation.needsAnalysis ? analyzer : nil, directory: directory, hiding: hiding
        ) { scene in
            guard found.get() == nil, expectation.isMet(by: scene) else { return }
            found.set(scene)
            done.signal()
        }
        watcher.run(until: done, timeout: timeout)
        let totals = watcher.totals
        if var scene = found.get() {
            scene.totals = totals
            return scene
        }
        if let failure = watcher.failure { throw MobileControlError.message("\(failure) (\(totals))") }
        throw MobileControlError.message("the screen did not \(expectation.failure) within \(timeout) s: \(totals)")
    }
}
