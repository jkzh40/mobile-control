import Foundation
import MobileControlKit

/// A running session: the xcodebuild process that hosts the runner, how to
/// reach the runner, and the session's directory of files.
public struct SessionRecord: ProcessRecord, Sendable {
    public let device: DiscoveredDevice
    public let host: String
    public let port: UInt16
    public let token: String
    public let pid: Int32
    /// Holds xcodebuild's log, the result bundle, the journal, the app logs
    /// and consoles, and the files of the steps run in the session.
    public let directory: URL
    public let started: Date
    /// The process group of each app's log stream, by bundle identifier.
    public var logStreams: [String: Int32] = [:]
    /// How far each app's log has been read, in bytes.
    public var logOffsets: [String: UInt64] = [:]
    /// The keys of the log errors a step's result listed, by bundle identifier.
    public var listedLogErrors: [String: Set<String>] = [:]
    /// The process group of each app's console, by bundle identifier.
    public var consoles: [String: Int32] = [:]
    /// How far each app's console file has been read, in bytes.
    public var consoleOffsets: [String: UInt64] = [:]
    /// The apps found installed, by bundle identifier. An app that was not
    /// found is looked up again at its next use.
    public var installedApps: [String: AppInfo] = [:]
    /// The crash reports already reported, by file name.
    public var reportedCrashes: [String] = []
    /// The process group of a device's log recorder.
    public var deviceLogRecorder: Int32?
    /// True when a command started the session for itself and the commands
    /// after it. It ends after its idle timeout.
    public var lingers: Bool?
    /// The narration that runs until the session stops.
    public var narration: Narration?

    public var client: RunnerClient { RunnerClient(host: host, port: port, token: token) }
    var log: URL { directory.appending(path: "xcodebuild.log") }
    public var journal: SessionJournal { SessionJournal(file: directory.appending(path: "journal.jsonl")) }

    /// A new directory for the files of one run in the session.
    public func newRunDirectory() -> URL { directory.appending(path: Timestamp.directoryName(Date())) }
}

/// One record per device, under the XDG state directory, so any CLI process,
/// or the MCP server, finds a session another started.
public struct SessionStore: Sendable {
    public let directory: URL

    public init(directory: URL = XDGDirectories.sessions) { self.directory = directory }

    /// The device's session, when its xcodebuild still runs. A record whose
    /// process has ended is removed, with the log streams and consoles it left.
    public func session(for device: String) throws -> SessionRecord? {
        try records.load(device, onStale: Self.stopProcesses)
    }

    public func all() throws -> [SessionRecord] { try records.all(onStale: Self.stopProcesses) }

    /// Ends the processes that write the session's logs and consoles.
    static func stopProcesses(of session: SessionRecord) {
        AppLog.stopStreams(of: session)
        AppConsole.stopAll(of: session)
    }

    func save(_ record: SessionRecord) throws { try records.save(record, for: record.device.identifier) }

    func remove(_ device: String) { records.remove(device) }

    private var records: ProcessRecordStore<SessionRecord> {
        ProcessRecordStore(directory: directory, kind: "session")
    }

    func newSessionDirectory(_ device: String) -> URL {
        directory.appending(path: "\(Timestamp.directoryName(Date()))-\(device)")
    }
}

enum Timestamp {
    static func directoryName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }
}
