import Darwin
import Foundation
import MobileControlKit

/// Streams a simulator app's log into the session directory, and reads the
/// errors and faults written since the last read.
///
/// The stream takes the app's process at the default level and above, and
/// leaves out Apple's subsystems: at the debug level a simulator writes tens
/// of thousands of lines in seconds, almost all Apple's. It starts with the
/// first step on the app and ends with the session: a shell watches the
/// session's xcodebuild and stops the stream when it ends, so a session that
/// times out does not leave it running.
///
/// A device's log needs root through `log collect`, so devices have none.
enum AppLog {
    /// The file an app's stream writes to.
    static func file(_ bundleIdentifier: String, session: SessionRecord) -> URL {
        session.directory.appending(path: "logs/\(bundleIdentifier).ndjson")
    }

    /// Starts the app's stream unless it runs. Simulators only.
    static func ensureStream(_ bundleIdentifier: String, session: inout SessionRecord) throws {
        guard session.device.kind == .simulator else { return }
        if let group = session.logStreams[bundleIdentifier], kill(group, 0) == 0 { return }
        let executable = try executableName(bundleIdentifier, simulator: session.device.identifier)
        let predicate =
            "process == \"\(executable.replacingOccurrences(of: "\"", with: "\\\""))\" "
            + "AND NOT (subsystem BEGINSWITH \"com.apple.\")"
        let script = """
            xcrun simctl spawn "$1" log stream --style ndjson --level default --predicate "$2" &
            stream=$!
            while kill -0 "$3" 2>/dev/null && kill -0 "$stream" 2>/dev/null; do sleep 2; done
            kill "$stream" 2>/dev/null
            """
        let log = file(bundleIdentifier, session: session)
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let group = try ProcessRunner.spawnDetached(
            ["/bin/sh", "-c", script, "sh", session.device.identifier, predicate, String(session.pid)],
            currentDirectory: session.directory, log: log, append: true)
        session.logStreams[bundleIdentifier] = group
    }

    /// The errors and faults written since the last read, and where the read
    /// stopped: after the last whole line.
    static func newErrors(_ bundleIdentifier: String, session: inout SessionRecord) throws -> [LogLine] {
        let log = file(bundleIdentifier, session: session)
        guard let handle = try? FileHandle(forReadingFrom: log) else { return [] }
        defer { try? handle.close() }
        let offset = session.logOffsets[bundleIdentifier] ?? 0
        try handle.seek(toOffset: offset)
        let data = try handle.readToEnd() ?? Data()
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return [] }
        session.logOffsets[bundleIdentifier] = offset + UInt64(lastNewline - data.startIndex + 1)
        return parse(data[data.startIndex...lastNewline]).filter { $0.level == "Error" || $0.level == "Fault" }
    }

    private struct Event: Decodable {
        let timestamp: String?
        let messageType: String?
        let subsystem: String?
        let category: String?
        let eventMessage: String?
    }

    /// The log events in ndjson. Lines that are not events, such as the
    /// stream's opening note, are skipped.
    static func parse(_ data: Data) -> [LogLine] {
        data.split(separator: 0x0A).compactMap { line in
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(line)), let message = event.eventMessage
            else { return nil }
            return LogLine(
                time: event.timestamp ?? "", level: event.messageType ?? "Default",
                subsystem: event.subsystem.flatMap { $0.isEmpty ? nil : $0 },
                category: event.category.flatMap { $0.isEmpty ? nil : $0 }, message: message)
        }
    }

    /// Stops the session's streams: each stream's shell leads a process group.
    static func stopStreams(of session: SessionRecord) {
        for group in session.logStreams.values { kill(-group, SIGTERM) }
    }

    /// The app's executable, which the log names its process by.
    private static func executableName(_ bundleIdentifier: String, simulator: String) throws -> String {
        let info = try ProcessRunner.run(["xcrun", "simctl", "appinfo", simulator, bundleIdentifier], capture: true)
        let plist = try? PropertyListSerialization.propertyList(from: Data(info.standardOutput.utf8), format: nil)
        guard let executable = (plist as? [String: Any])?["CFBundleExecutable"] as? String else {
            throw MobileControlError.message("\(bundleIdentifier) is not installed on the simulator")
        }
        return executable
    }
}
