import Darwin
import Foundation
import MobileControlKit

/// Launches an app with its standard output and standard error going to
/// `logs/<bundle-id>.console` in the session directory, each line after the
/// time the Mac received it and without the carriage return devicectl's
/// terminal adds, and reads the lines written since the last read.
///
/// devicectl or simctl launches the app and stays attached to its output
/// until the app ends. A shell leads the process group of that launch and of
/// the filter that stamps each line. It ends the group when the session's
/// xcodebuild ends, so a session that times out does not leave it running.
/// The group ends with SIGKILL: devicectl passes SIGTERM on to the app, and
/// the app goes on running after its console, as after a session without one.
/// The shell's own standard error goes nowhere once the launch starts, so
/// its notice of the killed `sleep` stays out of the console file.
enum AppConsole {
    static func file(_ bundleIdentifier: String, session: SessionRecord) -> URL {
        session.directory.appending(path: "logs/\(bundleIdentifier).console")
    }

    /// The command that ends the app's running process and launches it
    /// attached to its output, with launch's arguments and environment.
    static func command(_ launch: Launch, on device: DiscoveredDevice) throws -> [String] {
        switch device.kind {
        case .physical:
            var command = [
                "xcrun", "devicectl", "device", "process", "launch", "--console", "--terminate-existing",
                "--device", device.identifier,
            ]
            if !launch.environment.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                command += [
                    "--environment-variables", String(decoding: try encoder.encode(launch.environment), as: UTF8.self),
                ]
            }
            return command + [launch.bundleIdentifier, "--"] + launch.arguments
        case .simulator:
            // simctl passes its own variables named SIMCTL_CHILD_NAME to the app as NAME.
            let environment = launch.environment.sorted { $0.key < $1.key }.map { "SIMCTL_CHILD_\($0.key)=\($0.value)" }
            return ["/usr/bin/env"] + environment + [
                "xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", device.identifier,
                launch.bundleIdentifier,
            ] + launch.arguments
        }
    }

    /// The longest start waits for the app's process. devicectl started it
    /// within 0.5 s on an iPad Pro.
    static let launchTimeout: TimeInterval = 30
    /// The wait between looks for the app's process.
    static let launchLook: TimeInterval = 0.25

    /// Ends the app's console, then launches the app attached to a new one,
    /// which appends to the app's console file, and waits for the app's
    /// process. The runner then activates the process: XCTest's state of an
    /// app it terminated stays notRunning after devicectl launches it, so the
    /// runner cannot wait for it. Throws ConsoleLaunchFailed when the launch
    /// ends or the process does not show within launchTimeout.
    static func start(_ launch: Launch, session: inout SessionRecord) throws {
        stop(launch.bundleIdentifier, session: &session)
        let app = launch.bundleIdentifier
        guard let executable = try session.appInfo(app)?.executable else {
            throw MobileControlError.message("\(app) is not installed on \(session.device.name)")
        }
        let console = file(app, session: session)
        let start = (try? FileManager.default.attributesOfItem(atPath: console.path)[.size] as? UInt64) ?? 0
        let group = try spawn(launch, session: session)
        session.consoles[app] = group
        let deadline = Date().addingTimeInterval(Self.launchTimeout)
        func written() -> String {
            var offset: UInt64? = start
            let wrote = (try? WholeLines.read(console, after: &offset))?.isEmpty == false
            return wrote ? ": the step's console has what it wrote" : ", and wrote nothing"
        }
        while try !appRuns(app, executable: executable, on: session.device) {
            guard ProcessRunner.isRunning(group) else {
                session.consoles[app] = nil
                throw ConsoleLaunchFailed(reason: "the console launch of \(app) ended\(written())")
            }
            guard Date() < deadline else {
                throw ConsoleLaunchFailed(
                    reason: "\(app) did not start within \(Int(Self.launchTimeout)) s of its console launch\(written())"
                )
            }
            Thread.sleep(forTimeInterval: Self.launchLook)
        }
    }

    /// Whether the app runs: on a device, a process runs the app's
    /// executable. On a simulator, launchd lists a pid for the app's job.
    private static func appRuns(_ app: String, executable: String, on device: DiscoveredDevice) throws -> Bool {
        switch device.kind {
        case .physical:
            struct Processes: Decodable {
                struct Result: Decodable { let runningProcesses: [Process] }
                struct Process: Decodable { let executable: String? }
                let result: Result
            }
            let processes = try Devicectl.json(["device", "info", "processes", "--device", device.identifier]) {
                try JSONDecoder().decode(Processes.self, from: $0).result.runningProcesses
            }
            return processes.contains { $0.executable?.hasSuffix(".app/\(executable)") == true }
        case .simulator:
            let jobs = try ProcessRunner.run(
                ["xcrun", "simctl", "spawn", device.identifier, "launchctl", "list"], capture: true
            ).standardOutput
            return simulatorJobRuns(app, in: jobs)
        }
    }

    /// Whether `launchctl list` shows a pid for the app's job, which it
    /// labels `UIKitApplication:<bundle-id>[…]`. A job that ended shows `-`.
    static func simulatorJobRuns(_ app: String, in jobs: String) -> Bool {
        jobs.split(separator: "\n").contains { line in
            let fields = line.split(separator: "\t")
            return fields.count == 3 && Int(fields[0]) != nil && fields[2].hasPrefix("UIKitApplication:\(app)[")
        }
    }

    private static func spawn(_ launch: Launch, session: SessionRecord) throws -> Int32 {
        let script = """
            session=$1
            shift
            "$@" 2>&1 | /usr/bin/perl -MPOSIX=strftime -MTime::HiRes=time -ne 'BEGIN { $| = 1 } chomp; s/\\r$//; my $t = time; printf "%s.%03d %s\\n", strftime("%Y-%m-%d %H:%M:%S", localtime $t), ($t - int $t) * 1000, $_' &
            console=$!
            exec 2>/dev/null
            while kill -0 "$session" 2>/dev/null && kill -0 "$console" 2>/dev/null; do sleep 2; done
            kill -KILL 0
            """
        let console = file(launch.bundleIdentifier, session: session)
        try FileManager.default.createDirectory(
            at: console.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try ProcessRunner.spawnDetached(
            ["/bin/sh", "-c", script, "sh", String(session.pid)] + command(launch, on: session.device),
            currentDirectory: session.directory, log: console, append: true)
    }

    /// Ends the app's console, when it has one. The app goes on running.
    static func stop(_ bundleIdentifier: String, session: inout SessionRecord) {
        guard let group = session.consoles.removeValue(forKey: bundleIdentifier) else { return }
        kill(-group, SIGKILL)
    }

    /// Ends the session's consoles. The apps go on running.
    static func stopAll(of session: SessionRecord) {
        for group in session.consoles.values { kill(-group, SIGKILL) }
    }

    /// The apps whose console still runs.
    static func running(in session: SessionRecord) -> [String] {
        session.consoles.filter { ProcessRunner.isRunning($0.value) }.keys.sorted()
    }

    /// The lines written since the last read, up to the last whole line.
    static func newLines(_ bundleIdentifier: String, session: inout SessionRecord) throws -> [String] {
        let data = try WholeLines.read(
            file(bundleIdentifier, session: session), after: &session.consoleOffsets[bundleIdentifier])
        return data.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
    }
}

struct ConsoleLaunchFailed: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// Reads a file that another process appends to, a whole line at a time.
enum WholeLines {
    /// The bytes after offset up to and including the last newline, and
    /// moves offset past them. Empty when the file does not exist.
    static func read(_ file: URL, after offset: inout UInt64?) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        let start = offset ?? 0
        try handle.seek(toOffset: start)
        let data = try handle.readToEnd() ?? Data()
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return Data() }
        let lines = data[data.startIndex...lastNewline]
        offset = start + UInt64(lines.count)
        return Data(lines)
    }
}
