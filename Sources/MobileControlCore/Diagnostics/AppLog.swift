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
    static func file(_ bundleIdentifier: String, session: SessionRecord) -> URL {
        session.directory.appending(path: "logs/\(bundleIdentifier).ndjson")
    }

    /// Starts the app's stream unless it runs. Simulators only.
    static func ensureStream(_ bundleIdentifier: String, session: inout SessionRecord) throws {
        guard session.device.kind == .simulator else { return }
        if let group = session.logStreams[bundleIdentifier], kill(group, 0) == 0 { return }
        guard let executable = try session.appInfo(bundleIdentifier)?.executable else {
            throw MobileControlError.message("\(bundleIdentifier) is not installed on the simulator")
        }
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
        let data = try WholeLines.read(
            file(bundleIdentifier, session: session), after: &session.logOffsets[bundleIdentifier])
        return errors(data)
    }

    /// The errors and faults in ndjson, with shortened paths. Only they
    /// are shortened: the regex costs more than the parse on a long log.
    static func errors(_ data: Data) -> [LogLine] {
        parse(data).compactMap { line in
            guard line.level == "Error" || line.level == "Fault" else { return nil }
            var line = line
            line.message = shortened(line.message)
            return line
        }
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

    /// The message with each path into a simulator app's container from the
    /// container on: `<bundle>/App.app/Font.ttf`. The containers' UUIDs
    /// change with each install, and the paths outweigh the messages.
    static func shortened(_ message: String) -> String {
        message.replacing(containerPath) { match in "<\(match.output.1.lowercased())>" }
    }

    nonisolated(unsafe) private static let containerPath =
        #/(?:file://)?/[^\s"']*?/Devices/[0-9A-F-]{36}/data/Containers/(Bundle|Data|Shared)/(?:Application|AppGroup)/[0-9A-F-]{36}/#

    /// The errors to list in a step's result: those of errors, folded, that
    /// no earlier result listed, up to limit of them. listed holds the keys
    /// of the errors listed before, and gains those listed now. omitted
    /// counts the distinct errors left out over the limit, and repeated the
    /// lines of errors listed before.
    static func unlisted(_ errors: [LogLine], listed: inout Set<String>, limit: Int) -> (
        errors: [LogLine], omitted: Int, repeated: Int
    ) {
        let new = errors.filter { !listed.contains($0.key) }
        let repeated = errors.filter { listed.contains($0.key) }.reduce(0) { $0 + ($1.count ?? 1) }
        let shown = Array(new.prefix(limit))
        listed.formUnion(shown.map(\.key))
        return (shown, new.count - shown.count, repeated)
    }

    /// Stops the session's streams: each stream's shell leads a process group.
    static func stopStreams(of session: SessionRecord) {
        for group in session.logStreams.values { kill(-group, SIGTERM) }
    }
}
