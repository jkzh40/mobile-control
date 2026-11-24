import Foundation
import MobileControlKit

/// Finds the crash reports an app left during a session, copies them next to
/// the step's files and summarizes them.
///
/// A simulator writes its reports on the Mac, among the Mac's own and those
/// of every other simulator, so a report must name the simulator. A device
/// keeps its reports, which devicectl lists and copies.
enum CrashReports {
    /// How long to wait for the report of an app that exited. ReportCrash
    /// writes it a moment after the exit. An app that exits without crashing
    /// leaves none, and costs the whole wait.
    static let reportTimeout: TimeInterval = 10
    static let frameCount = 8

    /// The newest report of bundleIdentifier on the device since the session
    /// started that has not been reported, copied into directory. Nil when
    /// none arrives in time.
    static func find(
        _ bundleIdentifier: String, session: SessionRecord, into directory: URL
    ) throws -> (summary: CrashSummary, name: String)? {
        let deadline = Date().addingTimeInterval(reportTimeout)
        var examined = Set(session.reportedCrashes)
        while true {
            let candidates =
                session.device.kind == .simulator
                ? try simulatorReports(since: session.started, device: session.device.identifier)
                : try deviceReports(since: session.started, device: session.device.identifier)
            for candidate in candidates where !examined.contains(candidate.name) {
                examined.insert(candidate.name)
                guard let report = try candidate.load(bundleIdentifier, directory) else { continue }
                return (try summary(of: report.text, file: report.file), candidate.name)
            }
            if Date() >= deadline { return nil }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    private struct Candidate {
        let name: String
        /// The report copied into a directory, when it is the app's on the
        /// session's device.
        let load: (_ bundleIdentifier: String, _ directory: URL) throws -> Report?
    }

    struct Report {
        let file: URL
        let text: String
    }

    private static func simulatorReports(since: Date, device: String) throws -> [Candidate] {
        let reports = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/DiagnosticReports")
        guard FileManager.default.fileExists(atPath: reports.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(
            at: reports, includingPropertiesForKeys: [.contentModificationDateKey])
        return files.filter { file in
            file.pathExtension == "ips"
                && ((try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast) >= since
        }.map { file in
            Candidate(name: file.lastPathComponent) { bundleIdentifier, directory in
                let text = try String(contentsOf: file, encoding: .utf8)
                guard header(of: text)?.bundleID == bundleIdentifier,
                    text.contains("com.apple.CoreSimulator.SimDevice.\(device)")
                else { return nil }
                let copy = directory.appending(path: file.lastPathComponent)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: file, to: copy)
                return Report(file: copy, text: text)
            }
        }
    }

    private struct FileList: Decodable {
        struct Result: Decodable { let files: [File] }
        struct File: Decodable {
            struct Metadata: Decodable { let lastModDate: Date? }
            let relativePath: String
            let metadata: Metadata?
        }
        let result: Result
    }

    private static func deviceReports(since: Date, device: String) throws -> [Candidate] {
        let list = FileManager.default.temporaryDirectory.appending(path: "mobile-control-crashes-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: list) }
        try ProcessRunner.run(
            [
                "xcrun", "devicectl", "device", "info", "files", "--device", device, "--domain-type",
                "systemCrashLogs", "--json-output", list.path, "--quiet",
            ], capture: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = ISO8601DateFormatter.withFractionalSeconds.date(from: text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text))
            }
            return date
        }
        let files: [FileList.File]
        do {
            files = try decoder.decode(FileList.self, from: Data(contentsOf: list)).result.files
        } catch {
            throw MobileControlError.message("devicectl returned an invalid crash log list: \(error)")
        }
        return files.filter { $0.relativePath.hasSuffix(".ips") && ($0.metadata?.lastModDate ?? .distantPast) >= since }
            .map { file in
                let name = URL(fileURLWithPath: file.relativePath).lastPathComponent
                return Candidate(name: name) { bundleIdentifier, directory in
                    let staging = FileManager.default.temporaryDirectory.appending(
                        path: "mobile-control-crash-\(UUID())-\(name)")
                    defer { try? FileManager.default.removeItem(at: staging) }
                    try ProcessRunner.run(
                        [
                            "xcrun", "devicectl", "device", "copy", "from", "--device", device, "--domain-type",
                            "systemCrashLogs", "--source", file.relativePath, "--destination", staging.path, "--quiet",
                        ], capture: true)
                    let text = try String(contentsOf: staging, encoding: .utf8)
                    guard header(of: text)?.bundleID == bundleIdentifier else { return nil }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let copy = directory.appending(path: name)
                    try? FileManager.default.removeItem(at: copy)
                    try FileManager.default.moveItem(at: staging, to: copy)
                    return Report(file: copy, text: text)
                }
            }
    }

    struct Header: Decodable {
        let bundleID: String?
        let appName: String?
        let name: String?
        let timestamp: String?

        enum CodingKeys: String, CodingKey {
            case bundleID, name, timestamp
            case appName = "app_name"
        }
    }

    /// An .ips file is a JSON header line, then the JSON report.
    static func header(of text: String) -> Header? {
        guard let line = text.split(separator: "\n", maxSplits: 1).first else { return nil }
        return try? JSONDecoder().decode(Header.self, from: Data(line.utf8))
    }

    private struct Body: Decodable {
        struct Exception: Decodable {
            let type: String?
            let signal: String?
        }
        struct Termination: Decodable {
            let indicator: String?
            let reasons: [String]?
        }
        struct Thread: Decodable {
            struct Frame: Decodable {
                let imageIndex: Int?
                let symbol: String?
                let imageOffset: Int?
            }
            let frames: [Frame]?
            let triggered: Bool?
        }
        struct Image: Decodable { let name: String? }
        let procName: String?
        let exception: Exception?
        let termination: Termination?
        let faultingThread: Int?
        let threads: [Thread]?
        let usedImages: [Image]?
    }

    /// The report's process, exception, signal, termination reason and the
    /// crashed thread's top frames.
    static func summary(of text: String, file: URL) throws -> CrashSummary {
        let parts = text.split(separator: "\n", maxSplits: 1)
        let header = header(of: text)
        guard parts.count == 2 else { throw MobileControlError.message("\(file.path) has no report after its header") }
        let body: Body
        do {
            body = try JSONDecoder().decode(Body.self, from: Data(parts[1].utf8))
        } catch {
            throw MobileControlError.message("cannot read the crash report \(file.path): \(error)")
        }
        let threads = body.threads ?? []
        let crashed =
            body.faultingThread.flatMap { threads.indices.contains($0) ? threads[$0] : nil }
            ?? threads.first { $0.triggered == true }
        let images = body.usedImages ?? []
        let frames = (crashed?.frames ?? []).prefix(frameCount).map { frame in
            let image = frame.imageIndex.flatMap { images.indices.contains($0) ? images[$0].name : nil } ?? "?"
            return "\(image)  \(frame.symbol ?? "+\(frame.imageOffset ?? 0)")"
        }
        let reason = ([body.termination?.indicator].compactMap { $0 } + (body.termination?.reasons ?? []))
            .joined(separator: "; ")
        return CrashSummary(
            file: file.path, process: body.procName ?? header?.appName ?? header?.name ?? "?",
            time: header?.timestamp, exception: body.exception?.type, signal: body.exception?.signal,
            reason: reason.isEmpty ? nil : reason, frames: Array(frames))
    }
}

extension ISO8601DateFormatter {
    static var withFractionalSeconds: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}
