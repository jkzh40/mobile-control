import Foundation
import MobileControlKit

/// A running session: the xcodebuild process that hosts the runner, how to
/// reach the runner, and the session's directory of files.
public struct SessionRecord: Codable, Sendable {
    public let device: DiscoveredDevice
    public let host: String
    public let port: UInt16
    public let token: String
    public let pid: Int32
    /// Holds xcodebuild's log, the result bundle, the journal, the app logs
    /// and the files of the steps run in the session.
    public let directory: URL
    public let started: Date
    /// The process group of each app's log stream, by bundle identifier.
    public var logStreams: [String: Int32] = [:]
    /// How far each app's log has been read, in bytes.
    public var logOffsets: [String: UInt64] = [:]
    /// The apps found installed, by bundle identifier. An app that was not
    /// found is looked up again at its next launch or activate.
    public var installedApps: [String] = []
    /// The crash reports already reported, by file name.
    public var reportedCrashes: [String] = []
    /// The process group of a device's log recorder.
    public var deviceLogRecorder: Int32?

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
    /// process has ended is removed, with the log streams it left.
    public func session(for device: String) throws -> SessionRecord? {
        let file = recordFile(device)
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record: SessionRecord
        do {
            record = try decoder.decode(SessionRecord.self, from: data)
        } catch {
            throw MobileControlError.message(
                "cannot read the session record \(file.path): \(error). Remove it after its xcodebuild has ended.")
        }
        guard ProcessRunner.isRunning(record.pid) else {
            AppLog.stopStreams(of: record)
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return record
    }

    public func all() throws -> [SessionRecord] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { try session(for: $0.deletingPathExtension().lastPathComponent) }
    }

    func save(_ record: SessionRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder.prettyPrinted.encode(record).write(
            to: recordFile(record.device.identifier), options: .atomic)
    }

    func remove(_ device: String) { try? FileManager.default.removeItem(at: recordFile(device)) }

    /// A new directory for a session on the device.
    func newSessionDirectory(_ device: String) -> URL {
        directory.appending(path: "\(Timestamp.directoryName(Date()))-\(device)")
    }

    private func recordFile(_ device: String) -> URL { directory.appending(path: "\(device).json") }
}

enum Timestamp {
    static func directoryName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }
}
