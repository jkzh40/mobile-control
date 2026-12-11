import AVFoundation
import Darwin
import Foundation

/// A screen recording in progress: the recorder's process and its file.
public struct Recording: ProcessRecord, Sendable {
    public let device: String
    public let pid: Int32
    public let file: URL
    public let started: Date
}

/// Records a device's screen on demand, from its session's frames. A worker
/// process, the mobile-control executable's record-worker, owns each
/// recording: it records until it gets SIGINT, then writes its file. One
/// record per device, under the XDG state directory, lets another CLI
/// process stop it.
public struct ScreenRecorder: Sendable {
    /// How long a worker may take to start, and to write its file once
    /// stopped. The start covers the worker's first-frame wait.
    static let startTimeout: TimeInterval = StreamRecorder.firstFrameTimeout + 10
    static let stopTimeout: TimeInterval = 60
    /// The worker prints it once its first frame is written.
    public static let startedLine = "Recording started"

    public let directory: URL

    public init(directory: URL = XDGDirectories.recordings) { self.directory = directory }

    /// The device's recording, when its worker still runs.
    public func recording(for device: String) throws -> Recording? { try records.load(device) }

    /// Runs worker, which records into file, an .mp4, and returns once it
    /// records.
    public func start(_ device: DiscoveredDevice, into file: URL, worker: [String]) throws -> Recording {
        if let running = try recording(for: device.identifier) {
            throw MobileControlError.message("\(device.name) is already recording into \(running.file.path)")
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = directory.appending(path: "\(device.identifier).log")
        let pid = try ProcessRunner.spawnDetached(worker, currentDirectory: directory, log: log)
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while !Self.hasStarted(log) {
            guard ProcessRunner.isRunning(pid), Date() < deadline else {
                kill(pid, SIGINT)
                let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                throw MobileControlError.message("the recorder did not start:\n\(output)")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let recording = Recording(device: device.identifier, pid: pid, file: file, started: Date())
        try records.save(recording, for: device.identifier)
        return recording
    }

    /// Stops the recording and returns its file once the worker wrote it.
    public func stop(_ recording: Recording) throws -> URL {
        defer { records.remove(recording.device) }
        kill(recording.pid, SIGINT)
        if !ProcessRunner.waitForExit(recording.pid, timeout: Self.stopTimeout) {
            kill(recording.pid, SIGTERM)
            throw MobileControlError.message("the recorder \(recording.pid) did not finish; sent it SIGTERM")
        }
        let log = directory.appending(path: "\(recording.device).log")
        guard FileManager.default.fileExists(atPath: recording.file.path) else {
            throw MobileControlError.message(
                "the recorder wrote no \(recording.file.path):\n\((try? String(contentsOf: log, encoding: .utf8)) ?? "")"
            )
        }
        return recording.file
    }

    private static func hasStarted(_ log: URL) -> Bool {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return false }
        return text.contains(startedLine)
    }

    private var records: ProcessRecordStore<Recording> { ProcessRecordStore(directory: directory, kind: "recording") }
}

/// Cuts a part of a video without re-encoding it.
public enum VideoClip {
    /// The clip's file when none is given: the recording's name with the
    /// times, next to it.
    public static func defaultFile(for source: URL, from start: Double, to end: Double) -> URL {
        source.deletingLastPathComponent().appending(
            path: "\(source.deletingPathExtension().lastPathComponent)-"
                + String(format: "%.1fs-%.1fs.mp4", start, end))
    }

    /// Writes the part of source from start to end seconds to destination, an .mp4.
    public static func cut(_ source: URL, from start: Double, to end: Double, into destination: URL) throws {
        guard start >= 0, end > start else { throw MobileControlError.message("a clip runs from 0 or more to later") }
        let asset = AVURLAsset(url: source)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw MobileControlError.message("cannot export \(source.path)")
        }
        try? FileManager.default.removeItem(at: destination)
        export.outputURL = destination
        export.outputFileType = .mp4
        export.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        let done = DispatchSemaphore(value: 0)
        export.exportAsynchronously { done.signal() }
        done.wait()
        guard export.status == .completed else {
            throw MobileControlError.message(
                "cannot cut \(source.path): \(export.error?.localizedDescription ?? "export \(export.status.rawValue)")"
            )
        }
    }
}
