import Darwin
import Foundation
import MobileControlKit

public struct SessionOptions: Sendable {
    /// Reuse the device's last runner build, when it has one, instead of building.
    public var reuseBuild: Bool
    public var recordsVideo: Bool
    /// Seconds without a request after which the runner ends the session.
    public var idleTimeout: TimeInterval

    public init(reuseBuild: Bool = false, recordsVideo: Bool = false, idleTimeout: TimeInterval = 1800) {
        self.reuseBuild = reuseBuild
        self.recordsVideo = recordsVideo
        self.idleTimeout = idleTimeout
    }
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
        let source = try RunnerBuild(layout: layout, device: device.identifier, team: team)
            .testRun(reuse: options.reuseBuild)
        let directory = store.sessionDirectory(device.identifier)
        try? FileManager.default.removeItem(at: directory)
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
        let record = SessionRecord(
            device: device.identifier, host: Self.host(of: device), port: port, token: token, pid: pid,
            directory: directory, recordsVideo: options.recordsVideo, started: Date())
        note("starting a session on \(device.name)")
        do {
            try waitUntilReady(record)
        } catch {
            kill(pid, SIGTERM)
            throw MobileControlError.message("\(error.localizedDescription)\n\(Self.tail(of: log))")
        }
        try store.save(record)
        return record
    }

    /// Ends the session. Returns the screen recordings it made, copied into
    /// output.
    @discardableResult
    public func stop(_ record: SessionRecord, videosInto output: URL?) throws -> [URL] {
        defer { store.remove(record.device) }
        _ = try? record.client.send(.stop, timeout: 10)
        let deadline = Date().addingTimeInterval(Self.stopTimeout)
        while ProcessRunner.isRunning(record.pid), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if ProcessRunner.isRunning(record.pid) {
            kill(record.pid, SIGTERM)
            throw MobileControlError.message("xcodebuild \(record.pid) did not end; sent it SIGTERM")
        }
        guard record.recordsVideo, let output else { return [] }
        return try ResultBundle(path: record.resultBundle, root: layout.root).copyVideos(into: output)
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
