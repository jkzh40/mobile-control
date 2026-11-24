import AVFoundation
import Darwin
import Foundation

/// A screen recording in progress: the recorder's process and its file.
public struct Recording: Codable, Sendable {
    public let device: String
    public let pid: Int32
    public let file: URL
    public let started: Date
}

/// Records a device's screen on demand, apart from any session: `simctl io
/// recordVideo` for a simulator, `devicectl device capture screen-record` for
/// a device that has the capability. Each recorder runs until it gets SIGINT,
/// then writes its file. One record per device, under the XDG state
/// directory, lets another CLI process stop it.
public struct ScreenRecorder: Sendable {
    /// How long a recorder may take to start, and to write its file once
    /// stopped.
    static let startTimeout: TimeInterval = 15
    static let stopTimeout: TimeInterval = 60

    public let directory: URL

    public init(directory: URL = XDGDirectories.recordings) { self.directory = directory }

    /// The device's recording, when its recorder still runs.
    public func recording(for device: String) throws -> Recording? {
        guard let data = FileManager.default.contents(atPath: recordFile(device).path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recording = try decoder.decode(Recording.self, from: data)
        guard ProcessRunner.isRunning(recording.pid) else {
            try? FileManager.default.removeItem(at: recordFile(device))
            return nil
        }
        return recording
    }

    /// Starts recording into file, an .mp4, and returns once the recorder
    /// records.
    public func start(_ device: DiscoveredDevice, into file: URL) throws -> Recording {
        if let running = try recording(for: device.identifier) {
            throw MobileControlError.message("\(device.name) is already recording into \(running.file.path)")
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let command =
            device.kind == .simulator
            ? ["xcrun", "simctl", "io", device.identifier, "recordVideo", "--codec", "h264", "--force", file.path]
            : [
                "xcrun", "devicectl", "device", "capture", "screen-record", "--device", device.identifier,
                "--destination", file.path,
            ]
        let log = directory.appending(path: "\(device.identifier).log")
        let pid = try ProcessRunner.spawnDetached(command, currentDirectory: directory, log: log)
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        while !Self.hasStarted(log) {
            guard ProcessRunner.isRunning(pid), Date() < deadline else {
                kill(pid, SIGINT)
                let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                let advice =
                    device.kind == .physical
                    ? "\nA device without devicectl's screen recording records through Xcode: "
                        + "start its session with --video." : ""
                throw MobileControlError.message("the recorder did not start:\n\(output)\(advice)")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let recording = Recording(device: device.identifier, pid: pid, file: file, started: Date())
        let encoder = JSONEncoder.prettyPrinted
        try encoder.encode(recording).write(to: recordFile(device.identifier), options: .atomic)
        return recording
    }

    /// Stops the recording and returns its file once the recorder wrote it.
    public func stop(_ recording: Recording) throws -> URL {
        defer { try? FileManager.default.removeItem(at: recordFile(recording.device)) }
        kill(recording.pid, SIGINT)
        let deadline = Date().addingTimeInterval(Self.stopTimeout)
        while ProcessRunner.isRunning(recording.pid), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if ProcessRunner.isRunning(recording.pid) {
            kill(recording.pid, SIGTERM)
            throw MobileControlError.message("the recorder \(recording.pid) did not finish; sent it SIGTERM")
        }
        guard FileManager.default.fileExists(atPath: recording.file.path) else {
            let log = directory.appending(path: "\(recording.device).log")
            throw MobileControlError.message(
                "the recorder wrote no \(recording.file.path):\n\((try? String(contentsOf: log, encoding: .utf8)) ?? "")"
            )
        }
        return recording.file
    }

    /// simctl says "Recording started" and devicectl "Recording" once frames
    /// flow.
    private static func hasStarted(_ log: URL) -> Bool {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return false }
        return text.contains("Recording started")
            || text.range(of: #"(?m)^Recording\b"#, options: .regularExpression) != nil
    }

    private func recordFile(_ device: String) -> URL { directory.appending(path: "\(device).json") }
}

/// Cuts a part of a video without re-encoding it.
public enum VideoClip {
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
