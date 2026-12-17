import Foundation
import MobileControlKit

public struct JournalEntry: Codable, Sendable, Equatable {
    public enum Event: String, Codable, Sendable {
        case sessionStarted, step, recordingStarted, recordingStopped, markStarted, markStopped, sessionStopped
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
    /// The run the step was in: one call that plays steps, named by the
    /// time it started.
    public var run: String?
    /// Whether the step was in the prologue that sets up the app for a run.
    public var prologue: Bool?
    public var result: StepResult?
    /// The app's log, and how far it ran when the step ended, in bytes.
    public var log: String?
    public var logOffset: UInt64?
    public var file: String?
    /// The device logs a session wrote when it stopped.
    public var logs: [String]?
    /// The app's errors and faults, folded: a step's since the step before,
    /// or the device logs' when the session stopped.
    public var logErrors: [LogLine]?
    /// The name of the mark that starts or stops.
    public var mark: String?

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
        _ step: Step, result: StepResult, run: String, bundleIdentifier: String?, log: URL?, logOffset: UInt64?,
        logErrors: [LogLine]
    ) -> JournalEntry {
        var entry = JournalEntry(event: .step)
        entry.step = step
        entry.run = run
        entry.prologue = step.isPrologue ? true : nil
        entry.result = result
        entry.bundleIdentifier = bundleIdentifier
        entry.log = log?.path
        entry.logOffset = logOffset
        entry.logErrors = logErrors.isEmpty ? nil : logErrors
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

/// An entry with its sequence number, its line in the journal, counted
/// from 1.
public struct NumberedEntry: Encodable, Sendable {
    public let seq: Int
    public let entry: JournalEntry

    public init(seq: Int, entry: JournalEntry) {
        self.seq = seq
        self.entry = entry
    }

    enum Key: String, CodingKey { case seq }

    public func encode(to encoder: any Encoder) throws {
        try entry.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(seq, forKey: .seq)
    }
}

/// A named range of a journal's entries, from the entry after its start to
/// the entry before its stop, or to the end while it is open. Marks nest,
/// and do not overlap partly.
public struct JournalMark: Equatable, Sendable {
    public enum Edge: String, CaseIterable, Sendable { case start, stop }

    public var name: String
    /// The sequence numbers of the start and stop entries.
    public var start: Int
    public var stop: Int?

    /// The marks of entries, in the order they started.
    public static func marks(_ entries: [JournalEntry]) -> [JournalMark] {
        var marks: [JournalMark] = []
        var open: [Int] = []
        for (index, entry) in entries.enumerated() {
            guard let name = entry.mark else { continue }
            if entry.event == .markStarted {
                open.append(marks.count)
                marks.append(JournalMark(name: name, start: index + 1))
            } else if entry.event == .markStopped, let at = open.lastIndex(where: { marks[$0].name == name }) {
                marks[open.remove(at: at)].stop = index + 1
            }
        }
        return marks
    }

    /// Throws when entries do not let edge be appended: a start of a mark
    /// that is open, a stop of one that is not, or a stop of one that has a
    /// mark open inside it.
    static func check(_ edge: Edge, _ name: String, in entries: [JournalEntry]) throws {
        let open = marks(entries).filter { $0.stop == nil }.map(\.name)
        switch edge {
        case .start:
            if open.contains(name) { throw MobileControlError.message("the mark \(name) is open") }
        case .stop:
            guard open.contains(name) else { throw MobileControlError.message("no mark \(name) is open") }
            if let inner = open.last, inner != name {
                throw MobileControlError.message("stop the mark \(inner) first: marks nest and do not overlap")
            }
        }
    }
}

/// A session's journal: a JSON line per event, in the order they happened,
/// in the session directory. It is the session's record for review, and it
/// replays as a plan.
public struct SessionJournal: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    func append(_ entry: JournalEntry) throws {
        try LockedFile(file).append(Self.line(entry))
    }

    private static func line(_ entry: JournalEntry) throws -> Data {
        var line = try encoder.encode(entry)
        line.append(0x0A)
        return line
    }

    /// The entries, in order: entry n is on line n + 1. A last line without
    /// its newline is being written, and is left out. Throws for a journal
    /// of another schema.
    public func entries() throws -> [JournalEntry] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [] }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).dropLast()
        let entries = try lines.enumerated().map { index, line in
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

    /// Appends the start or stop of a mark. Returns the mark entry's
    /// sequence number.
    public func mark(_ edge: JournalMark.Edge, _ name: String) throws -> Int {
        // The lock spans the check, so another process cannot append a
        // mark between it and the append.
        let locked = try LockedFile(file)
        let entries = try entries()
        try JournalMark.check(edge, name, in: entries)
        var entry = JournalEntry(event: edge == .start ? .markStarted : .markStopped)
        entry.mark = name
        try locked.append(Self.line(entry))
        return entries.count + 1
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

    /// The JSON line of an entry and its sequence number, as the journal
    /// writes entries.
    public static func line(_ entry: NumberedEntry) throws -> String {
        String(decoding: try encoder.encode(entry), as: UTF8.self)
    }
}
