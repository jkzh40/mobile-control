import Foundation
import MobileControlKit
import XCTest

@testable import MobileControlCore

final class NarrationTests: XCTestCase {
    private typealias Word = NarrationTranscript.Word

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func phrase(_ words: (String, Double)...) -> [Word] { words.map { Word(text: $0.0, start: $0.1) } }

    private func described(_ entries: [JournalEntry]) -> [String] {
        entries.map { entry in
            let text =
                switch entry.event {
                case .note: "note \(entry.note ?? "")"
                default: "\(entry.event.rawValue) \(entry.mark ?? "")"
                }
            return text + String(format: " @%.2f", entry.time.timeIntervalSince(start))
        }
    }

    /// A transcriber writes commas where a speaker pauses, and runs a mark
    /// into the sentence before it.
    func testSpokenMarksBecomeMarksAndTheOtherWordsStayNotes() {
        let phrases = [
            phrase(
                ("This", 0), (" button", 0.24), (" flickered.", 0.42), (" Mark,", 1.3), (" start", 1.6),
                (" Login.", 1.9)),
            phrase(
                ("Now", 3.96), (" I", 4.08), (" type", 4.32), (" it,", 4.5), (" Mark", 5.34), (" stop", 5.76),
                (" login.", 6)),
            phrase(("Mark's", 7), (" dark", 7.3), (" checkout.", 7.6)),
            phrase(("Mark", 9), (" start.", 9.3)),
        ]

        XCTAssertEqual(
            described(NarrationTranscript.entries(phrases, startedAt: start)),
            [
                "note This button flickered. @0.00", "markStarted login @1.30", "note Now I type it @3.96",
                "markStopped login @5.34", "note Mark's dark checkout. @7.00", "note Mark start. @9.00",
            ])
        XCTAssertTrue(NarrationTranscript.entries(phrases, startedAt: start).allSatisfy { $0.source == .voice })
    }

    /// A word's time in the audio is a time in the journal, and through the
    /// recording that runs then, a second that clip takes.
    func testAWordsTimeLandsInTheJournalAndInTheRecordingThatRuns() throws {
        let narrated = NarrationTranscript.entries(
            [phrase(("The", 3.2), (" list", 3.4), (" jumped.", 3.6))], startedAt: start)
        let entries = JournalEntry.inserting(
            narrated,
            into: [
                JournalEntry(time: start, event: .sessionStarted),
                .recording(.recordingStarted, file: URL(fileURLWithPath: "/tmp/run/recording.mp4"), time: start + 1),
                JournalEntry(time: start + 5, event: .step),
                .recording(.recordingStopped, file: URL(fileURLWithPath: "/tmp/run/recording.mp4"), time: start + 9),
            ]
        ).entries

        XCTAssertEqual(entries.map(\.event), [.sessionStarted, .recordingStarted, .note, .step, .recordingStopped])
        XCTAssertEqual(entries[2].time, start + 3.2)
        let moment = try XCTUnwrap(JournalExport.recordingMoment(at: 2, in: entries))
        XCTAssertEqual(moment.seq, 2)
        XCTAssertEqual(moment.seconds, 2.2, accuracy: 0.001)
        XCTAssertTrue(JournalExport.summary(entries).contains("note (voice) The list jumped. [recording #2 at 2.2 s]"))
    }

    /// A spoken mark goes in among the steps it was said between, so that
    /// --export-plan --mark finds them. One the marks there do not allow
    /// stays a note.
    func testInsertedMarksRangeOverTheStepsBetweenThemAndAnUnmatchedStopStaysANote() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = SessionJournal(file: file)
        var started = JournalEntry(time: start, event: .sessionStarted)
        started.schema = JournalEntry.schema
        try journal.append(started)
        for second in [2.0, 4, 6] { try journal.append(JournalEntry(time: start + second, event: .step)) }
        let before = try Data(contentsOf: file).split(separator: 0x0A).prefix(2)

        try journal.insert([
            .mark(.start, "login", time: start + 3, source: .voice),
            .mark(.stop, "login", time: start + 5, source: .voice),
            .mark(.stop, "checkout", time: start + 7, source: .voice),
        ])

        let entries = try journal.entries()
        XCTAssertEqual(
            described(entries.dropLast()),
            [
                "sessionStarted  @0.00", "step  @2.00", "markStarted login @3.00", "step  @4.00",
                "markStopped login @5.00", "step  @6.00", "note mark stop checkout @7.00",
            ])
        XCTAssertEqual(entries.last?.event, .inserted)
        XCTAssertEqual(entries.last?.inserted, [3, 5, 7])
        XCTAssertEqual(try Data(contentsOf: file).split(separator: 0x0A).prefix(2), before)
        XCTAssertEqual(JournalMark.marks(entries), [JournalMark(name: "login", start: 3, stop: 5)])
    }

    /// A spoken mark must nest with the typed marks after it too, not only
    /// with the ones before it.
    func testASpokenMarkThatWouldOverlapALaterTypedMarkStaysANote() {
        func typed(_ edge: JournalMark.Edge, _ name: String, _ second: Double) -> JournalEntry {
            .mark(edge, name, time: start + second)
        }
        let session = JournalEntry(time: start, event: .sessionStarted)
        let cases: [(typed: [JournalEntry], spoken: String)] = [
            ([typed(.start, "a", 1), typed(.stop, "a", 10)], "b"),
            ([typed(.start, "login", 8), typed(.stop, "login", 9)], "login"),
        ]
        for (marks, name) in cases {
            let merged = JournalEntry.inserting(
                [
                    .mark(.start, name, time: start + 5, source: .voice),
                    .mark(.stop, name, time: start + 12, source: .voice),
                ],
                into: [session] + marks
            ).entries
            XCTAssertTrue(JournalMark.nest(merged), "\(described(merged))")
            XCTAssertEqual(merged.filter { $0.source == .voice }.map(\.event), [.note, .note], "\(described(merged))")
        }
    }

    /// A follower that has read the journal sees the voice entries inserted
    /// before the end, and does not see the entries it read again.
    func testAFollowerSeesInsertedEntriesOnce() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = SessionJournal(file: file)
        var started = JournalEntry(time: start, event: .sessionStarted)
        started.schema = JournalEntry.schema
        try journal.append(started)
        for second in [2.0, 4, 6] { try journal.append(JournalEntry(time: start + second, event: .step)) }
        let known = try journal.entries()

        try journal.insert([.note("The list jumped.", time: start + 3, source: .voice)])
        try journal.append(JournalEntry(time: start + 8, event: .recordingStopped))

        let entries = try journal.entries()
        XCTAssertEqual(
            JournalEntry.unseen(in: entries, known: known).map { "#\($0 + 1) \(entries[$0].event.rawValue)" },
            ["#3 note", "#6 inserted", "#7 recordingStopped"])
        XCTAssertTrue(JournalExport.summary(entries, since: 4).contains("inserted #3"))
    }
}
