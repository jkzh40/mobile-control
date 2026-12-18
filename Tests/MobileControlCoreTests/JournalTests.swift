import Foundation
import MobileControlKit
import XCTest

@testable import MobileControlCore

final class JournalTests: XCTestCase {
    private func entry(
        _ step: Step, _ result: StepResult, app: String = "com.example.app", run: String = "run-1",
        logErrors: [LogLine] = []
    ) -> JournalEntry {
        .step(step, result: result, run: run, bundleIdentifier: app, log: nil, logOffset: nil, logErrors: logErrors)
    }

    private func ok(
        _ command: Command, prologue: Bool = false, run: String = "run-1",
        appState: AppState = .runningForeground
    ) -> JournalEntry {
        var result = StepResult(id: command.action, action: command.action, status: .ok, seconds: 0, output: nil)
        result.appState = appState
        return entry(Step(id: command.action, command, isPrologue: prologue), result, run: run)
    }

    private func prologue(run: String) -> [JournalEntry] {
        [
            ok(.activate(bundleIdentifier: "com.example.app"), prologue: true, run: run),
            ok(.idleWaits(enabled: true), prologue: true, run: run),
        ]
    }

    private func mark(_ event: JournalEntry.Event, _ name: String) -> JournalEntry {
        var entry = JournalEntry(event: event)
        entry.mark = name
        return entry
    }

    private func tap(_ identifier: String) -> Command { .tap(ElementQuery(ElementSelector(identifier: identifier))) }

    private func onRef(
        _ command: Command, _ output: Output?, resolved: ElementSelector?, status: StepResult.Status = .ok
    ) -> JournalEntry {
        var result = StepResult(
            id: command.action, action: command.action, status: status, seconds: 0.4, output: output)
        result.resolvedSelector = resolved
        return entry(Step(id: command.action, command), result)
    }

    /// Refs live only in their session, so a replay names each element by
    /// the selector the runner found it by.
    func testAnExportedPlanReplacesRefsWithTheResolvedSelectorsAndLeavesOutFailedSteps() throws {
        let ref = ElementQuery(ElementSelector(ref: "e1"))
        let save = ElementSelector(type: .button, identifier: "save")
        let row = ElementSelector(type: .cell, label: "Row")
        let thirdEdit = ElementSelector(type: .button, label: "Edit", index: 2)
        let gone = ElementSnapshot(exists: false, hittable: false)
        let unnamed = ElementSnapshot(
            exists: true, hittable: nil, type: "other", identifier: "", label: "",
            frame: Frame(x: 10, y: 20, width: 30, height: 40))
        let entries = [
            entry(
                Step(id: "activate", .activate(bundleIdentifier: "com.example.app")),
                StepResult(id: "activate", action: "activate", status: .ok, seconds: 0, output: nil)),
            onRef(.tap(ref), .element(ElementSnapshot(exists: true, hittable: nil)), resolved: save),
            onRef(.swipe(.up, on: ElementSelector(ref: "e2")), nil, resolved: row),
            onRef(.waitGone(ref), .element(gone), resolved: save),
            onRef(.exists(ElementSelector(ref: "e2")), .element(gone), resolved: row),
            onRef(.doubleTap(ref), .element(ElementSnapshot(exists: true, hittable: nil)), resolved: thirdEdit),
            onRef(.tap(ref), .element(unnamed), resolved: nil),
            onRef(.press(ref, seconds: 1), .element(unnamed), resolved: nil),
            entry(
                Step(.tap(ElementQuery(ElementSelector(identifier: "gone")))),
                StepResult(id: "missing", action: "tap", status: .failed, seconds: 5, error: "no element", output: nil)),
        ]

        let export = try JournalExport.plan(entries, keepsReads: true)
        let (plan, skipped) = (export.plan, export.skipped)

        XCTAssertEqual(plan?.bundleIdentifier, "com.example.app")
        XCTAssertEqual(
            plan?.commands.map(\.command),
            [
                .tap(ElementQuery(save)),
                .swipe(.up, on: row),
                .waitGone(ElementQuery(save)),
                .exists(row),
                .doubleTap(ElementQuery(thirdEdit)),
                .tapAt(Point(x: 25, y: 40), space: .points),
            ])
        XCTAssertEqual(
            skipped.map { $0.prefix { $0 != ":" } }, ["doubleTap", "press", "missing"],
            "the index is listed, as are the unnamed press and the tap that failed")
    }

    /// A tap that ran, but whose changes could not be read, changed the app,
    /// so the replay needs it.
    func testAFailedStepWhoseActionRanIsExported() throws {
        var ran = StepResult(
            id: "tap", action: "tap", status: .failed, seconds: 1, error: "the screen cannot be read", output: nil)
        ran.performed = true
        let entries = [
            entry(Step(tap("save")), ran),
            entry(
                Step(tap("gone")),
                StepResult(id: "missing", action: "tap", status: .failed, seconds: 5, error: "no element", output: nil)),
        ]

        let export = try JournalExport.plan(entries)

        XCTAssertEqual(export.plan?.commands.map(\.command), [tap("save")])
        XCTAssertEqual(export.skipped, ["missing: tap failed before it acted"])
    }

    /// A plan file reports no changes by default, and a whenUnchanged retry
    /// fails a plan that does not report them.
    func testAnExportedStepWithAWhenUnchangedRetryReportsItsChanges() throws {
        let retry = Retry(times: 2, whenUnchanged: true)
        let result = StepResult(id: "tap", action: "tap", status: .ok, seconds: 1, output: nil)
        let entries = [entry(Step(tap("about"), retry: retry), result), entry(Step(tap("save")), result)]

        let commands = try XCTUnwrap(JournalExport.plan(entries).plan?.commands)

        XCTAssertEqual(commands.map(\.reportsChanges), [true, nil])
        XCTAssertEqual(commands.first?.retry, retry)
    }

    /// Each call starts with an activate. Only one that brings the app back
    /// to the front, after the home button, replays.
    func testAnExportedPlanKeepsOnlyPrologueStepsThatChangeTheAppsStateAndNoReads() throws {
        let entries =
            prologue(run: "a") + [ok(tap("one"), run: "a"), ok(.tree(maxDepth: nil), run: "a")]
            + prologue(run: "b") + [ok(.button(.home), run: "b", appState: .runningBackgroundSuspended)]
            + prologue(run: "c") + [ok(tap("two"), run: "c"), ok(.idleWaits(enabled: false), prologue: true, run: "c")]

        let export = try JournalExport.plan(entries)

        XCTAssertEqual(
            export.plan?.commands.map(\.command),
            [
                tap("one"), .button(.home),
                .activate(bundleIdentifier: "com.example.app"), tap("two"), .idleWaits(enabled: false),
            ])
        XCTAssertEqual(export.readsLeftOut, 1)
        XCTAssertEqual(
            try JournalExport.plan(entries, range: .lastRun).plan?.commands.map(\.command),
            [tap("two"), .idleWaits(enabled: false)])
    }

    /// A session's pauses let the screen settle between calls. A replay
    /// waits for the tree instead, but only where the session saw it settle,
    /// or the wait would fail on a screen that never holds still.
    func testAnExportWaitsForTheScreenToSettleBeforeAStepThatActsAtOnce() throws {
        func changed(_ command: Command, settled: Bool) -> JournalEntry {
            var entry = ok(command)
            entry.result?.changes = ScreenChanges(added: ["e2 button"], removed: [], settled: settled)
            return entry
        }
        let point = Command.tapAt(Point(x: 1, y: 2), space: .points)
        let entries = [
            changed(tap("open"), settled: true), ok(point), changed(tap("spinner"), settled: false), ok(point),
            changed(tap("next"), settled: true), ok(.wait(ElementQuery(ElementSelector(identifier: "done")))),
        ]

        let export = try JournalExport.plan(entries)

        XCTAssertEqual(
            export.plan?.commands.map(\.command),
            [
                tap("open"), .waitStable(quietSeconds: ScreenChanges.quietSeconds, timeout: 5), point,
                tap("spinner"), point, tap("next"), .wait(ElementQuery(ElementSelector(identifier: "done"))),
            ])
    }

    /// A replay starts the app as the session did, instead of acting on
    /// whatever screen it is on.
    func testAnExportThatBeginsWithALaunchOrAnActivateStartsTheAppThatWay() throws {
        let launch = Launch(
            bundleIdentifier: "com.example.app", arguments: ["-demo"], environment: ["MODE": "test"], console: true)

        let launched = try XCTUnwrap(JournalExport.plan([ok(.launch(launch)), ok(tap("one"))]).plan)
        let activated = try XCTUnwrap(
            JournalExport.plan([ok(.activate(bundleIdentifier: "com.example.app")), ok(tap("one"))]).plan)
        let neither = try XCTUnwrap(JournalExport.plan([ok(tap("one"))]).plan)

        XCTAssertEqual(launched.initialState, .launch)
        XCTAssertEqual(launched.launchArguments, ["-demo"])
        XCTAssertEqual(launched.launchEnvironment, ["MODE": "test"])
        XCTAssertTrue(launched.launchConsole)
        XCTAssertEqual(launched.commands.map(\.command), [tap("one")])
        XCTAssertEqual(activated.initialState, .activate)
        XCTAssertEqual(activated.commands.map(\.command), [tap("one")])
        XCTAssertEqual(neither.initialState, .none)
    }

    func testAnExportWithAMarkLeavesOutTheStepsBeforeAndAfterIt() throws {
        let entries = [
            ok(tap("before")), mark(.markStarted, "flow"), ok(tap("one")), mark(.markStarted, "inner"),
            ok(tap("two")), mark(.markStopped, "inner"), mark(.markStopped, "flow"), ok(tap("after")),
        ]

        let export = try JournalExport.plan(entries, range: .mark("flow"))

        XCTAssertEqual(export.plan?.commands.map(\.command), [tap("one"), tap("two")])
    }

    /// CLI processes that share a session append at once: each line lands
    /// whole, after the others.
    func testConcurrentAppendsKeepEveryLineWhole() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = SessionJournal(file: file)
        let writers = 8
        let lines = 100
        let entries = (0..<writers).map { writer in
            (0..<lines).map { line in ok(tap("\(writer)-\(line)-" + String(repeating: "x", count: 2000))) }
        }
        let failures = Locked<[String]>([])
        DispatchQueue.concurrentPerform(iterations: writers) { writer in
            for entry in entries[writer] {
                do {
                    try journal.append(entry)
                } catch {
                    failures.modify { $0.append("\(error)") }
                }
            }
        }

        XCTAssertEqual(failures.get(), [])
        XCTAssertEqual(try journal.entries().count, writers * lines)
    }

    func testAMarkStopsOnlyWhenItIsTheInnermostOpenOne() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = SessionJournal(file: file)
        _ = try journal.mark(.start, "outer")
        _ = try journal.mark(.start, "inner")

        XCTAssertThrowsError(try journal.mark(.stop, "outer"), "the marks would overlap")
        XCTAssertThrowsError(try journal.mark(.stop, "other"), "no such mark is open")
        XCTAssertNoThrow(try journal.mark(.stop, "inner"))
        XCTAssertNoThrow(try journal.mark(.stop, "outer"))
    }

    /// An agent reads what happened since its last call: the cursor a
    /// summary returns leaves out every entry the summary showed.
    func testTwoSummariesWithTheReturnedCursorNeverRepeatAnEntry() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = SessionJournal(file: file)
        func next(_ summary: String) throws -> Int {
            try XCTUnwrap(summary.split(separator: "\n").last.flatMap { Int($0.dropFirst("next: ".count)) })
        }
        func shown(_ summary: String) -> Set<Substring> {
            Set(summary.split(separator: "\n").compactMap { $0.hasPrefix("#") ? $0.prefix { $0 != " " } : nil })
        }
        try journal.append(ok(tap("one")))
        try journal.append(ok(tap("two")))
        let first = JournalExport.summary(try journal.entries())
        try journal.append(ok(tap("three")))
        let second = JournalExport.summary(try journal.entries(), since: try next(first))

        XCTAssertEqual(shown(first), ["#1", "#2"])
        XCTAssertEqual(shown(second), ["#3"])
        XCTAssertEqual(try next(second), 3)
    }

    func testTheSummaryListsCrashesAndFoldsRepeatedLogErrors() {
        var crashed = StepResult(
            id: "tap", action: "tap", status: .failed, seconds: 0, error: "the app exited during the step", output: nil,
            appExited: true)
        crashed.crash = CrashSummary(
            file: "/tmp/a.ips", process: "App", time: nil, exception: "EXC_BAD_ACCESS", signal: "SIGSEGV", reason: nil,
            frames: [])
        let error = LogLine(time: "t", level: "Error", subsystem: nil, category: nil, message: "token failed")
        let logged = StepResult(id: "tree", action: "tree", status: .ok, seconds: 0, output: nil)
        var older = logged
        older.logErrors = [LogLine(time: "t", level: "Fault", subsystem: nil, category: nil, message: "map failed")]

        let summary = JournalExport.summary([
            entry(Step(.tap(ElementQuery(ElementSelector(identifier: "x")))), crashed),
            entry(Step(.tree(maxDepth: nil)), logged, logErrors: [error, error]),
            entry(Step(.tree(maxDepth: nil)), older),
        ])

        XCTAssertTrue(summary.contains("3 steps, 1 failed"))
        XCTAssertTrue(summary.contains("crash App EXC_BAD_ACCESS SIGSEGV /tmp/a.ips"))
        XCTAssertTrue(summary.contains("2× error token failed"))
        XCTAssertTrue(summary.contains("1× fault map failed"), "an entry from before entries held logErrors")
    }

    /// A repro that starts elsewhere than the app's last launch replays on
    /// a stale app, and one that drops the failed step or runs past it does
    /// not reproduce the failure.
    func testAReproPlanRunsFromTheLastLaunchAndEndsAtTheFailedStep() throws {
        let launch = Command.launch(Launch(bundleIdentifier: "com.example.app"))
        var missing = StepResult(
            id: "tap", action: "tap", status: .failed, seconds: 5, error: "no element", output: nil)
        missing.appState = .runningForeground
        let entries = [
            ok(launch, run: "run-1"),
            ok(tap("first"), run: "run-1"),
            ok(launch, prologue: true, run: "run-2"),
            ok(tap("general"), run: "run-2"),
            entry(Step(id: "tap", tap("missing")), missing, run: "run-2"),
            ok(tap("after"), run: "run-3"),
        ]

        let failure = try ReportedFailure.last.position(in: entries)
        let plan = try XCTUnwrap(JournalExport.repro(entries, failure: failure).plan)

        XCTAssertEqual(failure, 4)
        XCTAssertEqual(plan.initialState, .launch)
        XCTAssertEqual(plan.commands.last?.command, tap("missing"))
        XCTAssertFalse(plan.commands.contains { $0.command == tap("first") || $0.command == tap("after") })
    }

    /// Each CLI call is its own run, so a secret an earlier run typed can
    /// still show on the screen at a later run's failure.
    func testASecretFromAnEarlierRunSinceTheLaunchRefusesTheScreen() throws {
        func typed(_ secret: String, run: String) -> JournalEntry {
            var typed = ok(.type(nil, text: "${\(secret)}", clear: false), run: run)
            typed.secrets = [secret]
            return typed
        }
        var missing = StepResult(
            id: "tap", action: "tap", status: .failed, seconds: 3, error: "no element", output: nil)
        missing.appState = .runningForeground
        let entries = [
            typed("OLD", run: "run-0"),
            ok(.launch(Launch(bundleIdentifier: "com.example.app")), run: "run-1"),
            typed("CODE", run: "run-2"),
            entry(Step(id: "tap", tap("missing")), missing, run: "run-3"),
        ]
        let secrets = BugReport.reproSecrets(entries, failure: 3)

        XCTAssertEqual(secrets, ["CODE"])
        let problem = BugReport.screenNowProblem(entries, failure: 3, secrets: secrets, sessionRuns: true)
        XCTAssertTrue(problem?.contains("CODE") == true, problem ?? "the screen read now")
    }

    /// --output names a directory of the user's: the report must not delete
    /// what it holds.
    func testAReportRefusesAnOutputDirectoryThatHoldsFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let notes = directory.appending(path: "notes.txt")
        try Data("keep me".utf8).write(to: notes)
        let journal = SessionJournal(file: directory.appending(path: "journal.jsonl"))
        try journal.append(
            entry(
                Step(id: "tap", tap("missing")),
                StepResult(id: "tap", action: "tap", status: .failed, seconds: 3, error: "no element", output: nil)))

        XCTAssertThrowsError(try BugReport.write(journal, failure: .last, into: directory, session: nil))
        XCTAssertEqual(try String(contentsOf: notes, encoding: .utf8), "keep me")
    }

    /// A clip of a recording during which a secret was typed shows its value.
    func testAReportCutsTheSecondsBeforeTheFailureAndNoClipOfASecret() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let file = URL(fileURLWithPath: "/tmp/run/recording.mp4")
        func step(_ command: Command, at seconds: Double, secrets: [String] = [], failed: Bool = false) -> JournalEntry
        {
            var entry = JournalEntry.step(
                Step(command),
                result: StepResult(
                    id: command.action, action: command.action, status: failed ? .failed : .ok, seconds: 0,
                    output: nil),
                run: "run-1", bundleIdentifier: "com.example.app", log: nil, logOffset: nil, logErrors: [],
                secrets: secrets)
            entry.time = start + seconds
            return entry
        }
        let entries = [
            JournalEntry.recording(.recordingStarted, file: file, time: start),
            step(tap("first"), at: 4),
            step(tap("missing"), at: 25, failed: true),
            .recording(.recordingStopped, file: file, time: start + 30),
        ]
        var typed = entries
        typed[1] = step(.type(nil, text: "${PASSWORD}", clear: false), at: 4, secrets: ["PASSWORD"])

        XCTAssertEqual(BugReport.clip(entries, failure: 2, seconds: 10), .cut(recording: file, from: 15, to: 25))
        guard case .missing(let reason) = BugReport.clip(typed, failure: 2, seconds: 10) else {
            return XCTFail("a clip of a recording with a secret")
        }
        XCTAssertTrue(reason.contains("PASSWORD"), reason)
    }
}
