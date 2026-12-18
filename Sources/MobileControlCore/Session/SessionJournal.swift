import Foundation
import MobileControlKit

public struct JournalEntry: Codable, Sendable, Equatable {
    public enum Event: String, Codable, Sendable {
        case sessionStarted, step, recordingStarted, recordingStopped, markStarted, markStopped, note, inserted,
            sessionStopped
    }

    /// Where an entry came from, when a person rather than mobile-control
    /// or a command wrote it.
    public enum Source: String, Codable, Sendable {
        /// Spoken during a narration, at the entry's time.
        case voice
    }

    /// The journal's schema, which a session's start records. A journal
    /// without one has schema 1.
    public static let schema = 3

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
    /// In a run with devices, the name of the session's device in the
    /// plan, and each device of the run by its name.
    public var planDevice: String?
    public var planDevices: [String: RunDevice]?
    /// Whether the step was in the prologue that sets up the app for a run.
    public var prologue: Bool?
    public var result: StepResult?
    /// The names of the secrets the step's run held values for. A recording
    /// cannot hide their values.
    public var secrets: [String]?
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
    /// A note's text.
    public var note: String?
    public var source: Source?
    /// The sequence numbers of the entries an insertion put among the
    /// earlier ones.
    public var inserted: [Int]?

    /// A device of a run with devices: as the plan names it, and the journal
    /// of its session.
    public struct RunDevice: Codable, Sendable, Equatable {
        public var device: String
        public var journal: String
    }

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
        logErrors: [LogLine], secrets: [String] = [], device: String? = nil, devices: [String: RunDevice]? = nil
    ) -> JournalEntry {
        var entry = JournalEntry(event: .step)
        entry.step = step
        entry.planDevice = device
        entry.planDevices = devices
        entry.run = run
        entry.secrets = secrets.isEmpty ? nil : secrets
        entry.prologue = step.isPrologue ? true : nil
        entry.result = result
        entry.bundleIdentifier = bundleIdentifier
        entry.log = log?.path
        entry.logOffset = logOffset
        entry.logErrors = logErrors.isEmpty ? nil : logErrors
        return entry
    }

    static func recording(_ event: Event, file: URL, time: Date = Date()) -> JournalEntry {
        var entry = JournalEntry(time: time, event: event)
        entry.file = file.path
        return entry
    }

    static func note(_ text: String, time: Date = Date(), source: Source? = nil) -> JournalEntry {
        var entry = JournalEntry(time: time, event: .note)
        entry.note = text
        entry.source = source
        return entry
    }

    static func mark(_ edge: JournalMark.Edge, _ name: String, time: Date = Date(), source: Source? = nil)
        -> JournalEntry
    {
        var entry = JournalEntry(time: time, event: edge == .start ? .markStarted : .markStopped)
        entry.mark = name
        entry.source = source
        return entry
    }

    static func inserted(_ seqs: [Int]) -> JournalEntry {
        var entry = JournalEntry(event: .inserted)
        entry.inserted = seqs
        return entry
    }

    static func sessionStopped(logs: [String], logErrors: [LogLine]) -> JournalEntry {
        var entry = JournalEntry(event: .sessionStopped)
        entry.logs = logs.isEmpty ? nil : logs
        entry.logErrors = logErrors.isEmpty ? nil : logErrors
        return entry
    }
}

extension JournalEntry {
    /// entries with inserted in time order: each after the last entry of
    /// its time or earlier, and after the session's start, and the indices
    /// the inserted ones took. An inserted mark that leaves the marks before
    /// or after it not nesting, as JournalMark.check says, becomes a note of
    /// its words, so that the marks stay ranges.
    static func inserting(_ inserted: [JournalEntry], into entries: [JournalEntry]) -> (
        entries: [JournalEntry], indices: [Int]
    ) {
        var merged = entries
        var indices: [Int] = []
        for entry in inserted.sorted(by: { $0.time < $1.time }) {
            let start = merged.first?.event == .sessionStarted ? 1 : 0
            let position = max(merged.lastIndex { $0.time <= entry.time }.map { $0 + 1 } ?? 0, start)
            merged.insert(entry, at: position)
            if let name = entry.mark, let edge = JournalMark.Edge(entry.event), !JournalMark.nest(merged) {
                merged[position] = .note("mark \(edge.rawValue) \(name)", time: entry.time, source: entry.source)
            }
            indices = indices.map { $0 >= position ? $0 + 1 : $0 } + [position]
        }
        return (merged, indices.sorted())
    }

    /// The indices of entries that known does not have: entries is known
    /// with entries inserted among it or appended to it.
    public static func unseen(in entries: [JournalEntry], known: [JournalEntry]) -> [Int] {
        var next = known.startIndex
        return entries.indices.filter { index in
            guard next < known.endIndex, entries[index] == known[next] else { return true }
            next += 1
            return false
        }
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
    public enum Edge: String, CaseIterable, Sendable {
        case start, stop

        init?(_ event: JournalEntry.Event) {
            switch event {
            case .markStarted: self = .start
            case .markStopped: self = .stop
            default: return nil
            }
        }
    }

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

    /// Throws when entries do not let edge be appended, as problem says.
    static func check(_ edge: Edge, _ name: String, in entries: [JournalEntry]) throws {
        if let problem = problem(edge, name, in: entries) { throw MobileControlError.message(problem) }
    }

    /// Why entries do not let edge be appended: a start of a mark that is
    /// open, a stop of one that is not, or a stop of one that has a mark
    /// open inside it. Nil when they do.
    static func problem(_ edge: Edge, _ name: String, in entries: [JournalEntry]) -> String? {
        problem(edge, name, open: marks(entries).filter { $0.stop == nil }.map(\.name))
    }

    /// Whether every mark edge of entries is allowed by the ones before it.
    static func nest(_ entries: [JournalEntry]) -> Bool {
        var open: [String] = []
        for entry in entries {
            guard let name = entry.mark, let edge = Edge(entry.event) else { continue }
            if problem(edge, name, open: open) != nil { return false }
            if edge == .start { open.append(name) } else { open.removeLast() }
        }
        return true
    }

    /// Why edge cannot follow the marks open, innermost last.
    private static func problem(_ edge: Edge, _ name: String, open: [String]) -> String? {
        switch edge {
        case .start:
            if open.contains(name) { return "the mark \(name) is open" }
        case .stop:
            guard open.contains(name) else { return "no mark \(name) is open" }
            if let inner = open.last, inner != name {
                return "stop the mark \(inner) first: marks nest and do not overlap"
            }
        }
        return nil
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
        try locked.append(Self.line(.mark(edge, name)))
        return entries.count + 1
    }

    /// Appends a note. Returns its sequence number.
    public func note(_ text: String) throws -> Int {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MobileControlError.message("a note needs text") }
        let locked = try LockedFile(file)
        let count = try entries().count
        try locked.append(Self.line(.note(text)))
        return count + 1
    }

    /// Puts entries that happened earlier into the journal at their times,
    /// as JournalEntry.inserting says, and appends an inserted entry with
    /// their sequence numbers, so that a reader past them learns of them.
    /// The entries after the first one inserted move down, so their
    /// sequence numbers grow.
    func insert(_ inserted: [JournalEntry]) throws {
        guard !inserted.isEmpty else { return }
        let locked = try LockedFile(file)
        let entries = try entries()
        let insertion = JournalEntry.inserting(inserted, into: entries)
        let merged = insertion.entries + [.inserted(insertion.indices.map { $0 + 1 })]
        let first = entries.indices.first { entries[$0] != merged[$0] } ?? entries.count
        let lines = data(of: entries.count)
        let kept = lines.prefix(first).reduce(0) { $0 + $1.count + 1 }
        guard ftruncate(locked.descriptor, off_t(kept)) == 0 else {
            throw MobileControlError.message("cannot truncate \(file.path): \(String(cString: strerror(errno)))")
        }
        try locked.append(merged[first...].reduce(into: Data()) { $0.append(try Self.line($1)) })
    }

    /// The journal's first count lines, without their newlines.
    private func data(of count: Int) -> [Data] {
        guard let data = FileManager.default.contents(atPath: file.path) else { return [] }
        return data.split(separator: 0x0A, omittingEmptySubsequences: false).prefix(count).map { Data($0) }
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
