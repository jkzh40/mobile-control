import Foundation
import MobileControlKit

/// A running session: the xcodebuild process that hosts the runner, and how to
/// reach the runner.
public struct SessionRecord: Codable, Sendable {
    public let device: String
    public let host: String
    public let port: UInt16
    public let token: String
    public let pid: Int32
    /// Holds xcodebuild's log and the result bundle.
    public let directory: URL
    public let recordsVideo: Bool
    public let started: Date

    public var client: RunnerClient { RunnerClient(host: host, port: port, token: token) }
    var log: URL { directory.appending(path: "xcodebuild.log") }
    var resultBundle: URL { directory.appending(path: "Session.xcresult") }
}

/// One record per device, under the XDG state directory, so any CLI process,
/// or the MCP server, finds a session another started.
public struct SessionStore: Sendable {
    public let directory: URL

    public init(directory: URL = XDGDirectories.sessions) { self.directory = directory }

    /// The device's session, when its xcodebuild still runs. A record whose
    /// process has ended is removed.
    public func session(for device: String) throws -> SessionRecord? {
        let file = recordFile(device)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(SessionRecord.self, from: Data(contentsOf: file))
        guard ProcessRunner.isRunning(record.pid) else {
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
        try JSONEncoder.prettyPrinted.encode(record).write(to: recordFile(record.device), options: .atomic)
    }

    func remove(_ device: String) { try? FileManager.default.removeItem(at: recordFile(device)) }

    /// Where a new session for the device keeps its files.
    func sessionDirectory(_ device: String) -> URL { directory.appending(path: device) }

    private func recordFile(_ device: String) -> URL { directory.appending(path: "\(device).json") }
}
