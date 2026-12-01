import Foundation
import MobileControlKit

public struct JournalEntry: Codable, Sendable, Equatable {
    public enum Event: String, Codable, Sendable {
        case sessionStarted, step, recordingStarted, recordingStopped, sessionStopped
    }

    /// The journal's schema, which a session's start records. A journal
    /// without one has schema 1.
    public static let schema = 2

    public var time: Date
    public var event: Event
    public var schema: Int?
    public var device: DiscoveredDevice?
    public var directory: String?
    /// The app a step acted on.
    public var bundleIdentifier: String?
    public var step: Step?
    /// Whether the step was in the prologue that sets up the app for a run.
    public var prologue: Bool?
    public var result: StepResult?
    /// The app's log, and how far it ran when the step ended, in bytes.
    public var log: String?
    public var logOffset: UInt64?
    public var file: String?
    /// The device logs a session wrote when it stopped, and their errors.
    public var logs: [String]?
    public var logErrors: [LogLine]?

    public init(time: Date = Date(), event: Event) {
        self.time = time
        self.event = event
    }

    static func sessionStarted(device: DiscoveredDevice, directory: URL) -> JournalEntry {
        var entry = JournalEntry(event: .sessionStarted)
        entry.schema = schema
        entry.device = device
        entry.directory = directory.path
        return entry
    }

    static func step(
        _ step: Step, result: StepResult, bundleIdentifier: String?, log: URL?, logOffset: UInt64?
    ) -> JournalEntry {
        var entry = JournalEntry(event: .step)
        entry.step = step
        entry.prologue = step.isPrologue ? true : nil
        entry.result = result
        entry.bundleIdentifier = bundleIdentifier
        entry.log = log?.path
        entry.logOffset = logOffset
        return entry
    }

    static func recording(_ event: Event, file: URL) -> JournalEntry {
        var entry = JournalEntry(event: event)
        entry.file = file.path
        return entry
    }

    static func sessionStopped(logs: [String], logErrors: [LogLine]) -> JournalEntry {
        var entry = JournalEntry(event: .sessionStopped)
        entry.logs = logs.isEmpty ? nil : logs
        entry.logErrors = logErrors.isEmpty ? nil : logErrors
        return entry
    }
}

/// A session's journal: a JSON line per event, in the order they happened,
/// in the session directory. It is the session's record for review, and it
/// replays as a plan.
public struct SessionJournal: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    func append(_ entry: JournalEntry) throws {
        var line = try Self.encoder.encode(entry)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// The entries, in order. Throws for a journal of another schema.
    public func entries() throws -> [JournalEntry] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [] }
        let entries = try data.split(separator: 0x0A).enumerated().map { index, line in
            do {
                return try Self.decoder.decode(JournalEntry.self, from: Data(line))
            } catch {
                throw MobileControlError.message("\(file.path) line \(index + 1) is not a journal entry: \(error)")
            }
        }
        if let start = entries.first, start.event == .sessionStarted, start.schema ?? 1 != JournalEntry.schema {
            throw MobileControlError.message(
                "\(file.path) has journal schema \(start.schema ?? 1); this mobile-control reads \(JournalEntry.schema)"
            )
        }
        return entries
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(ISO8601DateFormatter.withFractionalSeconds.string(from: date))
        }
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = ISO8601DateFormatter.withFractionalSeconds.date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "\(text) is not a time")
            }
            return date
        }
        return decoder
    }
}

/// A journal as a plan to replay, and as a summary to read.
public enum JournalExport {
    public static let defaultLastSteps = 30

    /// The steps that succeeded, as a plan on the first app a step acted on.
    /// A ref becomes the selector the runner found its element by. A tap on
    /// an element with neither an identifier nor a label becomes a tap at its
    /// centre. skipped lists the steps that cannot replay, and the steps whose
    /// selector needs an index, which rows added above can shift.
    public static func plan(_ entries: [JournalEntry]) -> (plan: Plan?, skipped: [String]) {
        var commands: [Step] = []
        var skipped: [String] = []
        var bundleIdentifier: String?
        for entry in entries where entry.event == .step {
            guard let step = entry.step, let result = entry.result, result.status == .ok else { continue }
            bundleIdentifier = bundleIdentifier ?? entry.bundleIdentifier
            if let command = replayable(step.command, result: result) {
                commands.append(Step(command))
                if step.command.selector?.ref != nil, let index = result.resolvedSelector?.index {
                    skipped.append(
                        "\(result.id): kept, but found by index \(index) among equal elements; check that it replays on the same one"
                    )
                }
            } else {
                skipped.append("\(result.id): \(step.command.action) on a ref whose element has no identifier or label")
            }
        }
        guard let bundleIdentifier else { return (nil, skipped) }
        return (Plan(bundleIdentifier: bundleIdentifier, initialState: .none, commands: commands), skipped)
    }

    /// Writes the plan of entries to file. Returns the lines that report it:
    /// the file and its step count, then each step skipped.
    public static func writePlan(_ entries: [JournalEntry], to file: URL) throws -> [String] {
        let (plan, skipped) = plan(entries)
        guard let plan else { throw MobileControlError.message("the journal has no step that succeeded") }
        try JSONEncoder.prettyPrinted.encode(plan).write(to: file)
        return ["wrote \(file.path): \(plan.commands.count) steps"] + skipped.map { "skipped \($0)" }
    }

    private static func replayable(_ command: Command, result: StepResult) -> Command? {
        guard command.selector?.ref != nil else { return command }
        if let selector = result.resolvedSelector { return command.replacingSelector(with: selector) }
        if case .tap = command, case .element(let element)? = result.output, let frame = element.frame {
            return .tapAt(frame.center, space: .points)
        }
        return nil
    }

    /// The session in short: its device and start, the step count, every
    /// failure, crash and recording, the most frequent log errors, and the
    /// last steps other than the prologues that succeeded.
    public static func summary(_ entries: [JournalEntry], lastSteps: Int = defaultLastSteps, logErrors: Int = 10)
        -> String
    {
        var lines: [String] = []
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm:ss.SSS"
        if let start = entries.first(where: { $0.event == .sessionStarted }), let device = start.device {
            lines.append(
                "session on \(device.name) (\(device.identifier)) from \(ISO8601DateFormatter().string(from: start.time))"
            )
            if let directory = start.directory { lines.append("files: \(directory)") }
        }
        let steps = entries.filter { $0.event == .step }
        let failed = steps.filter { $0.result?.status == .failed }
        lines.append("\(steps.count) steps, \(failed.count) failed")
        var notable: [String] = []
        for entry in steps {
            guard let result = entry.result else { continue }
            let at = time.string(from: entry.time)
            if result.status == .failed { notable.append("\(at) failed \(describe(entry)): \(result.error ?? "")") }
            if let crash = result.crash {
                notable.append(
                    "\(at) crash \(crash.process) \([crash.exception, crash.signal].compactMap { $0 }.joined(separator: " ")) \(crash.file)"
                )
            } else if result.appExited == true {
                notable.append("\(at) the app exited")
            }
        }
        for entry in entries where entry.event == .recordingStarted || entry.event == .recordingStopped {
            notable.append("\(time.string(from: entry.time)) \(entry.event.rawValue) \(entry.file ?? "")")
        }
        if !notable.isEmpty { lines += ["", "notable:"] + notable }
        let errors = LogLine.folded(
            steps.flatMap { $0.result?.logErrors ?? [] } + entries.flatMap { $0.logErrors ?? [] })
        if !errors.isEmpty {
            let total = errors.reduce(0) { $0 + ($1.count ?? 1) }
            lines += ["", "log errors: \(total) lines, \(errors.count) distinct; the most frequent:"]
            for line in errors.sorted(by: { ($0.count ?? 1) > ($1.count ?? 1) }).prefix(logErrors) {
                let message = line.message.count > 200 ? line.message.prefix(199) + "…" : line.message
                lines.append("\(line.count ?? 1)× \(line.level.lowercased()) \(message)")
            }
        }
        lines += ["", "last steps:"]
        let shown = steps.filter { $0.prologue != true || $0.result?.status != .ok }
        for entry in shown.suffix(lastSteps) {
            guard let result = entry.result else { continue }
            lines.append(
                "\(time.string(from: entry.time)) \(result.status.rawValue) \(describe(entry)) "
                    + String(format: "%.2f s", result.seconds))
        }
        return lines.joined(separator: "\n")
    }

    private static func describe(_ entry: JournalEntry) -> String {
        guard let step = entry.step else { return "" }
        var text = step.command.action
        if let selector = step.command.selector { text += " " + selector.description }
        if case .element(let element)? = entry.result?.output, step.command.selector?.ref != nil {
            text += " (\(element.type ?? "") \(element.identifier.map { "#\($0)" } ?? "") \(element.label ?? ""))"
        }
        return text
    }
}
