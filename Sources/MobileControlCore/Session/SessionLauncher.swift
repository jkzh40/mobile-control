import Darwin
import Foundation
import MobileControlKit

public struct SessionOptions: Sendable {
    /// Build the runner even when a build matches its sources.
    public var rebuild: Bool
    /// Record a device's log through Xcode for the whole session. The apps'
    /// lines land in the session directory when the session stops.
    public var recordsDeviceLog: Bool
    /// Seconds without a request after which the runner ends the session.
    public var idleTimeout: TimeInterval
    /// Whether a command started the session for itself and the commands
    /// after it. Nobody stops it: it ends after its idle timeout.
    public var lingers: Bool
    /// The narrate worker's command, which records the Mac's microphone
    /// until the session stops. Nil for no narration.
    public var narrator: [String]?

    /// The idle timeout of a session a command starts for itself: long
    /// enough for a script's next command, short enough to free the device
    /// soon after the script ends.
    public static let lingerTimeout: TimeInterval = 60

    public init(
        rebuild: Bool = false, recordsDeviceLog: Bool = false, idleTimeout: TimeInterval = 1800,
        lingers: Bool = false
    ) {
        self.rebuild = rebuild
        self.recordsDeviceLog = recordsDeviceLog
        self.idleTimeout = idleTimeout
        self.lingers = lingers
    }
}

/// What a stopped session left in its directory: the device log of each app.
public struct StoppedSession: Codable, Sendable {
    public let directory: String
    public let logs: [String]
}

/// Starts and stops sessions: an xcodebuild test run whose one test serves
/// requests until it is told to stop.
public struct SessionLauncher: Sendable {
    /// A device's first session can wait for Xcode to prepare it.
    static let readyTimeout: TimeInterval = 240
    /// How long the runner may take to answer stop. It answers after the
    /// step it is running. A runner that does not answer in time is ended
    /// with its xcodebuild.
    static let stopAnswerTimeout: TimeInterval = 10
    /// How long xcodebuild may take to end after the runner answered stop.
    static let stopTimeout: TimeInterval = 120
    /// xcodebuild ignores SIGTERM and SIGINT while it waits for a locked
    /// device, and ran for minutes after SIGTERM while its runner was busy.
    /// SIGKILL follows this grace.
    static let endGrace: TimeInterval = 5

    public let layout: ProjectLayout
    public let team: String?
    public let store: SessionStore

    public init(layout: ProjectLayout, team: String?, store: SessionStore = SessionStore()) {
        self.layout = layout
        self.team = team
        self.store = store
    }

    /// Starts a session. A lingering session on the device is stopped
    /// first, since it would end when idle.
    public func start(on device: DiscoveredDevice, options: SessionOptions) throws -> SessionRecord {
        if let running = try store.session(for: device.identifier) {
            guard running.lingers == true else {
                throw MobileControlError.message(
                    "\(device.name) already has a session (xcodebuild \(running.pid)); stop it first")
            }
            note("stopping the session a command started on \(device.name), which would end when idle")
            try stop(running)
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
            ])
        // xcodebuild waits for a locked device without saying so on its own output.
        if device.kind == .physical, try DeviceActivation.isLocked(device.identifier) {
            note("\(device.name) is locked: unlock it to continue. The start waits up to \(Int(Self.readyTimeout)) s.")
        }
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
            directory: directory, started: Date())
        record.lingers = options.lingers ? true : nil
        note("starting a session on \(device.name)")
        do {
            try waitUntilReady(record)
        } catch {
            Self.end(pid)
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
        if let narrator = options.narrator {
            do {
                record.narration = try Narrator.start(narrator, into: directory.appending(path: "narration.m4a"))
            } catch {
                try stop(record)
                throw error
            }
            try store.save(record)
        }
        return record
    }

    /// Ends the session, its narration, log streams and consoles, and writes
    /// the device log of each app the session acted on. The narration's
    /// entries go into the journal before the stop's. Returns what the
    /// session left. A runner that does not answer stop, or an xcodebuild
    /// that does not end after it, is ended with signals.
    @discardableResult
    public func stop(_ record: SessionRecord) throws -> StoppedSession {
        defer { store.remove(record.device.identifier) }
        if let narration = record.narration { Narrator.requestStop(narration) }
        SessionStore.stopProcesses(of: record)
        var logs: [URL] = []
        if let recorder = record.deviceLogRecorder {
            do {
                let apps = try record.journal.entries().compactMap(\.bundleIdentifier)
                    .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                let written = try DeviceLog.stop(record, recorder: recorder, apps: apps)
                logs = written.files
                for app in written.notInstalled { note("no device log for \(app): it is not installed on the device") }
            } catch {
                note("cannot write the device log: \(error.localizedDescription)")
            }
        }
        let answered: Bool
        do {
            answered = try record.client.send(.stop, timeout: Self.stopAnswerTimeout) == .stopping
        } catch {
            note("the runner did not stop: \(error.localizedDescription); ending xcodebuild \(record.pid)")
            answered = false
        }
        if !answered || !ProcessRunner.waitForExit(record.pid, timeout: Self.stopTimeout) {
            if answered { note("xcodebuild \(record.pid) did not end within \(Int(Self.stopTimeout)) s; ending it") }
            guard Self.end(record.pid) else {
                throw MobileControlError.message("xcodebuild \(record.pid) did not end after SIGKILL")
            }
        }
        let logErrors = LogLine.folded(try logs.flatMap { AppLog.errors(try Data(contentsOf: $0)) })
        if let narration = record.narration { Narrator.wait(for: narration) }
        try record.journal.append(.sessionStopped(logs: logs.map(\.path), logErrors: logErrors))
        return StoppedSession(directory: record.directory.path, logs: logs.map(\.path))
    }

    /// Ends an xcodebuild whose runner does not serve. False when it still
    /// runs after SIGKILL.
    @discardableResult
    private static func end(_ pid: pid_t) -> Bool {
        kill(pid, SIGTERM)
        if ProcessRunner.waitForExit(pid, timeout: endGrace) { return true }
        kill(pid, SIGKILL)
        return ProcessRunner.waitForExit(pid, timeout: endGrace)
    }

    private func waitUntilReady(_ record: SessionRecord) throws {
        let deadline = Date().addingTimeInterval(Self.readyTimeout)
        while Date() < deadline {
            guard ProcessRunner.isRunning(record.pid) else {
                throw MobileControlError.message("xcodebuild ended before the runner listened")
            }
            if let signal = StopRequest.signal.get() {
                throw MobileControlError.message(
                    "\(StopRequest.name(of: signal)) stopped the start before the runner listened")
            }
            if case .pong = try? record.client.send(.ping, timeout: 5) { return }
            Thread.sleep(forTimeInterval: 1)
        }
        let device = record.device
        if device.kind == .physical, try DeviceActivation.isLocked(device.identifier) {
            throw MobileControlError.message("\(device.name) stayed locked for \(Int(Self.readyTimeout)) s")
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
