import Foundation
import MobileControlKit
import XCTest

@testable import MobileControlCore

final class JournalTests: XCTestCase {
    private func entry(_ step: Step, _ result: StepResult, app: String = "com.example.app") -> JournalEntry {
        .step(step, result: result, bundleIdentifier: app, log: nil, logOffset: nil)
    }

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
    func testAnExportedPlanReplacesRefsWithTheResolvedSelectorsAndLeavesOutFailedSteps() {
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

        let (plan, skipped) = JournalExport.plan(entries)

        XCTAssertEqual(plan?.bundleIdentifier, "com.example.app")
        XCTAssertEqual(
            plan?.commands.map(\.command),
            [
                .activate(bundleIdentifier: "com.example.app"),
                .tap(ElementQuery(save)),
                .swipe(.up, on: row),
                .waitGone(ElementQuery(save)),
                .exists(row),
                .doubleTap(ElementQuery(thirdEdit)),
                .tapAt(Point(x: 25, y: 40), space: .points),
            ])
        XCTAssertEqual(
            skipped.map { $0.prefix { $0 != ":" } }, ["doubleTap", "press"],
            "the index is listed, as is the unnamed press")
    }

    func testAJournalOfAnotherSchemaFailsToRead() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"time":"2026-01-01T00:00:00.000Z","event":"sessionStarted"}"#.utf8).write(to: file)

        XCTAssertThrowsError(try SessionJournal(file: file).entries())
    }

    func testTheSummaryListsCrashesAndFoldsRepeatedLogErrors() {
        var crashed = StepResult(
            id: "tap", action: "tap", status: .failed, seconds: 0, error: "the app exited during the step", output: nil,
            appExited: true)
        crashed.crash = CrashSummary(
            file: "/tmp/a.ips", process: "App", time: nil, exception: "EXC_BAD_ACCESS", signal: "SIGSEGV", reason: nil,
            frames: [])
        let error = LogLine(time: "t", level: "Error", subsystem: nil, category: nil, message: "token failed")
        var logged = StepResult(id: "tree", action: "tree", status: .ok, seconds: 0, output: nil)
        logged.logErrors = [error, error]

        let summary = JournalExport.summary([
            entry(Step(.tap(ElementQuery(ElementSelector(identifier: "x")))), crashed),
            entry(Step(.tree(maxDepth: nil)), logged),
        ])

        XCTAssertTrue(summary.contains("2 steps, 1 failed"))
        XCTAssertTrue(summary.contains("crash App EXC_BAD_ACCESS SIGSEGV /tmp/a.ips"))
        XCTAssertTrue(summary.contains("2× error token failed"))
    }
}
