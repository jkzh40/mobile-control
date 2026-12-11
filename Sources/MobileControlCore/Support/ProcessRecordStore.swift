import Foundation

/// A record of a process that outlives the CLI call that started it, such as
/// a session's xcodebuild or a recording's worker.
protocol ProcessRecord: Codable {
    var pid: Int32 { get }
}

/// One JSON record per device in a directory, so that any CLI process finds
/// the process another started. A record whose process has ended is stale:
/// loading it removes it. The pid is read apart from the rest, so a record
/// that a later version cannot decode is still dropped once its process ends.
struct ProcessRecordStore<Record: ProcessRecord>: Sendable {
    let directory: URL
    /// What a record is, for errors: "session" or "recording".
    let kind: String

    private struct Pid: Decodable { let pid: Int32 }

    /// The device's record, when its process still runs. onStale gets a stale
    /// record that decodes before it is removed.
    func load(_ device: String, onStale: (Record) -> Void = { _ in }) throws -> Record? {
        let file = file(device)
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pid: Int32
        do {
            pid = try decoder.decode(Pid.self, from: data).pid
        } catch {
            throw UnreadableRecord(file: file, kind: kind, pid: nil, reason: "\(error)")
        }
        let record = Result { try decoder.decode(Record.self, from: data) }
        guard ProcessRunner.isRunning(pid) else {
            if case .success(let record) = record { onStale(record) }
            remove(device)
            return nil
        }
        do {
            return try record.get()
        } catch {
            throw UnreadableRecord(file: file, kind: kind, pid: pid, reason: "\(error)")
        }
    }

    /// The records whose processes still run. An unreadable record is noted
    /// and left out, so that one does not hide the others.
    func all(onStale: (Record) -> Void = { _ in }) throws -> [Record] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { file in
                do {
                    return try load(file.deletingPathExtension().lastPathComponent, onStale: onStale)
                } catch let error as UnreadableRecord {
                    note(error.localizedDescription)
                    return nil
                }
            }
    }

    /// Replaces the device's record. Concurrent processes take turns under
    /// the device's lock file. A temporary file left by a failed write is
    /// removed.
    func save(_ record: Record, for device: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder.prettyPrinted.encode(record)
        let temporary = directory.appending(path: "\(device).json.\(getpid()).tmp")
        try LockedFile(directory.appending(path: "\(device).lock")).holding {
            do {
                try data.write(to: temporary)
                guard rename(temporary.path, file(device).path) == 0 else {
                    throw MobileControlError.message(
                        "cannot replace \(file(device).path): \(String(cString: strerror(errno)))")
                }
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                throw error
            }
        }
    }

    func remove(_ device: String) { try? FileManager.default.removeItem(at: file(device)) }

    private func file(_ device: String) -> URL { directory.appending(path: "\(device).json") }
}

struct UnreadableRecord: LocalizedError {
    let file: URL
    let kind: String
    /// Nil when the record holds no pid.
    let pid: Int32?
    let reason: String

    var errorDescription: String? {
        let fix = pid.map { "it goes once process \($0) ends" } ?? "remove it"
        return "cannot read the \(kind) record \(file.path), \(fix): \(reason)"
    }
}
