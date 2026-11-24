import Darwin
import Foundation
import MobileControlKit

public struct SessionOptions: Sendable {
    /// Build the runner even when a build matches its sources.
    public var rebuild: Bool
    /// Record the screen through Xcode for the whole session. The recording
    /// lands in the session directory when the session stops.
    public var recordsVideo: Bool
    /// Record a device's log through Xcode for the whole session. The apps'
    /// lines land in the session directory when the session stops.
    public var recordsDeviceLog: Bool
    /// Seconds without a request after which the runner ends the session.
    public var idleTimeout: TimeInterval

    public init(
        rebuild: Bool = false, recordsVideo: Bool = false, recordsDeviceLog: Bool = false,
        idleTimeout: TimeInterval = 1800
    ) {
        self.rebuild = rebuild
        self.recordsVideo = recordsVideo
        self.recordsDeviceLog = recordsDeviceLog
        self.idleTimeout = idleTimeout
    }
}

/// What a stopped session left in its directory: Xcode's screen recordings
/// and the device log of each app.
public struct StoppedSession: Codable, Sendable {
    public let directory: String
    public let videos: [String]
    public let logs: [String]
}

/// Starts and stops sessions: an xcodebuild test run whose one test serves
/// requests until it is told to stop.
public struct SessionLauncher: Sendable {
    /// A device's first session can wait for Xcode to prepare it.
    static let readyTimeout: TimeInterval = 240
    static let stopTimeout: TimeInterval = 120

    public let layout: ProjectLayout
    public let team: String?
    public let store: SessionStore

    public init(layout: ProjectLayout, team: String?, store: SessionStore = SessionStore()) {
        self.layout = layout
        self.team = team
        self.store = store
    }

    public func start(on device: DiscoveredDevice, options: SessionOptions) throws -> SessionRecord {
        if let running = try store.session(for: device.identifier) {
            throw MobileControlError.message(
                "\(device.name) already has a session (xcodebuild \(running.pid)); stop it first")
        }
        let source = try RunnerBuild(layout: layout, device: device, team: team).testRun(rebuild: options.rebuild)
        let directory = store.newSessionDirectory(device.identifier)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let port = UInt16.random(in: 49152...65000)
        let token = UUID().uuidString
        // Next to the build's file: its paths are relative to its directory.
        let testRun = source.deletingLastPathComponent().appending(
            path: "\(TestRunFile.sessionPrefix)\(device.identifier).xctestrun")
        try TestRunFile.write(
            from: source, to: testRun,
            environment: [
                RunnerEnvironment.port: String(port), RunnerEnvironment.token: token,
                RunnerEnvironment.idleTimeout: String(Int(options.idleTimeout)),
            ],
            recordsVideo: options.recordsVideo)
        let log = directory.appending(path: "xcodebuild.log")
        let pid = try ProcessRunner.spawnDetached(
            [
                "xcodebuild", "test-without-building", "-xctestrun", testRun.path,
                "-destination", "id=\(device.identifier)", "-destination-timeout", "30",
                "-only-testing:\(TestRunFile.testIdentifier)",
                "-resultBundlePath", directory.appending(path: "Session.xcresult").path,
            ], currentDirectory: layout.root, log: log)
        var record = SessionRecord(
            device: device, host: Self.host(of: device), port: port, token: token, pid: pid,
            directory: directory, recordsVideo: options.recordsVideo, started: Date())
        note("starting a session on \(device.name)")
        do {
            try waitUntilReady(record)
        } catch {
            kill(pid, SIGTERM)
            throw MobileControlError.message("\(error.localizedDescription)\n\(Self.tail(of: log))")
        }
        if options.recordsDeviceLog {
            guard device.kind == .physical else {
                kill(pid, SIGTERM)
                throw MobileControlError.message(
                    "a simulator streams its app logs on its own; --device-log is for devices")
            }
            record.deviceLogRecorder = try DeviceLog.start(record)
        }
        try store.save(record)
        try record.journal.append(.sessionStarted(device: device, directory: directory))
        return record
    }

    /// Ends the session and its log streams, and writes the device log of
    /// each app the session acted on. Returns what the session left.
    @discardableResult
    public func stop(_ record: SessionRecord) throws -> StoppedSession {
        defer { store.remove(record.device.identifier) }
        AppLog.stopStreams(of: record)
        var logs: [URL] = []
        if let recorder = record.deviceLogRecorder {
            do {
                let apps = try record.journal.entries().compactMap(\.bundleIdentifier)
                    .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                logs = try DeviceLog.stop(record, recorder: recorder, apps: apps)
            } catch {
                note("cannot write the device log: \(error.localizedDescription)")
            }
        }
        _ = try? record.client.send(.stop, timeout: 10)
        let deadline = Date().addingTimeInterval(Self.stopTimeout)
        while ProcessRunner.isRunning(record.pid), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if ProcessRunner.isRunning(record.pid) {
            kill(record.pid, SIGTERM)
            throw MobileControlError.message("xcodebuild \(record.pid) did not end; sent it SIGTERM")
        }
        let videos =
            record.recordsVideo
            ? try ResultBundle(path: record.resultBundle, root: layout.root).copyVideos(into: record.directory) : []
        let logErrors = LogLine.folded(
            try logs.flatMap { AppLog.parse(try Data(contentsOf: $0)) }.filter {
                $0.level == "Error" || $0.level == "Fault"
            })
        try record.journal.append(
            .sessionStopped(videos: videos.map(\.path), logs: logs.map(\.path), logErrors: logErrors))
        return StoppedSession(directory: record.directory.path, videos: videos.map(\.path), logs: logs.map(\.path))
    }

    private func waitUntilReady(_ record: SessionRecord) throws {
        let deadline = Date().addingTimeInterval(Self.readyTimeout)
        while Date() < deadline {
            guard ProcessRunner.isRunning(record.pid) else {
                throw MobileControlError.message("xcodebuild ended before the runner listened")
            }
            if case .pong = try? record.client.send(.ping, timeout: 5) { return }
            Thread.sleep(forTimeInterval: 1)
        }
        throw MobileControlError.message("the runner did not answer within \(Int(Self.readyTimeout)) s")
    }

    /// A simulator shares the Mac's network. A device is reachable through
    /// the tunnel Xcode keeps open while it tests, by the name CoreDevice gives it.
    static func host(of device: DiscoveredDevice) -> String {
        device.kind == .simulator ? "127.0.0.1" : "\(device.identifier).coredevice.local"
    }

    static func tail(of log: URL, lines: Int = 30) -> String {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return "no xcodebuild log" }
        return "xcodebuild's last lines (\(log.path)):\n"
            + text.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }
}
