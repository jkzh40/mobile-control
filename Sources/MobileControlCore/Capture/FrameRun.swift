import Foundation
import MobileControlKit

/// What a run of frames delivered, for a person or a program to judge the
/// stream by: its rate, the gaps between frames and their size.
public struct FrameSummary: Codable, Sendable {
    public struct Spread: Codable, Sendable {
        public let median: Double
        public let p95: Double
        public let max: Double

        init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            func at(_ fraction: Double) -> Double { sorted[Int((Double(sorted.count - 1) * fraction).rounded())] }
            median = at(0.5)
            p95 = at(0.95)
            self.max = sorted[sorted.count - 1]
        }
    }

    public let frames: Int
    public let seconds: Double
    /// Frames over the time between the first and the last.
    public let framesPerSecond: Double?
    public let intervalMilliseconds: Spread?
    public let captureMilliseconds: Spread?
    public let kilobytes: Spread?
    public let orientations: [ScreenOrientation]
    /// Where the frames were written, one JPEG each.
    public let directory: String?
    /// Why the stream ended early.
    public let failure: String?
}

/// Collects a session's frames for a time or a count, and writes each as a
/// JPEG with its orientation tag when given a directory.
public enum FrameRun {
    public static func collect(
        session: SessionRecord, request: FrameRequest, seconds: TimeInterval, into directory: URL?
    ) throws -> FrameSummary {
        if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let collected = Locked<[(header: FrameHeader, arrival: TimeInterval)]>([])
        let writeFailure = Locked<String?>(nil)
        let started = ProcessInfo.processInfo.systemUptime
        let stream = try FrameStream(session: session, request: request) { frame in
            collected.modify { $0.append((frame.header, frame.arrival)) }
            guard let directory else { return }
            do {
                try OrientationTag.jpeg(frame.jpeg, orientation: frame.header.orientation.exifOrientation).write(
                    to: directory.appending(path: String(format: "%06d.jpg", frame.header.sequence)))
            } catch {
                writeFailure.modify { $0 = $0 ?? "cannot write a frame: \(error.localizedDescription)" }
            }
        }
        if !stream.waitUntilEnded(timeout: seconds) { stream.stop() }
        let frames = collected.get()
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let span = (frames.last?.arrival ?? 0) - (frames.first?.arrival ?? 0)
        let intervals = zip(frames.dropFirst(), frames).map { ($0.arrival - $1.arrival) * 1000 }
        return FrameSummary(
            frames: frames.count, seconds: elapsed,
            framesPerSecond: frames.count > 1 && span > 0 ? Double(frames.count - 1) / span : nil,
            intervalMilliseconds: .init(intervals),
            captureMilliseconds: .init(frames.map { $0.header.captureSeconds * 1000 }),
            kilobytes: .init(frames.map { Double($0.header.byteCount) / 1024 }),
            orientations: frames.map(\.header.orientation).reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
            directory: directory?.path, failure: writeFailure.get() ?? stream.failure)
    }
}
