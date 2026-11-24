import Foundation
import MobileControlKit
import XCTest

@testable import MobileControlCore

final class JournalTests: XCTestCase {
    private func entry(_ step: Step, _ result: StepResult, app: String = "com.example.app") -> JournalEntry {
        .step(step, result: result, bundleIdentifier: app, log: nil, logOffset: nil)
    }

    private func tapped(_ ref: String, _ element: ElementSnapshot) -> JournalEntry {
        entry(
            Step(id: "tap", .tap(ElementQuery(ElementSelector(ref: ref)))),
            StepResult(id: "tap", action: "tap", status: .ok, seconds: 0.4, output: .element(element)))
    }

    /// Refs live only in their session, so a replay names each element as it
    /// was when the step ran.
    func testAnExportedPlanReplacesRefsAndLeavesOutFailedSteps() {
        let frame = Frame(x: 10, y: 20, width: 30, height: 40)
        let entries = [
            entry(
                Step(id: "activate", .activate(bundleIdentifier: "com.example.app")),
                StepResult(id: "activate", action: "activate", status: .ok, seconds: 0, output: nil)),
            tapped(
                "e1", ElementSnapshot(exists: true, hittable: nil, type: "button", identifier: "save", label: "Save")),
            tapped("e2", ElementSnapshot(exists: true, hittable: nil, type: "cell", identifier: "", label: "Row")),
            tapped(
                "e3",
                ElementSnapshot(exists: true, hittable: nil, type: "other", identifier: "", label: "", frame: frame)),
            entry(
                Step(.press(ElementQuery(ElementSelector(ref: "e4")), seconds: 1)),
                StepResult(
                    id: "press", action: "press", status: .ok, seconds: 1,
                    output: .element(ElementSnapshot(exists: true, hittable: nil, type: "other")))),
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
                .tap(ElementQuery(ElementSelector(type: .button, identifier: "save"))),
                .tap(ElementQuery(ElementSelector(type: .cell, label: "Row"))),
                .tapAt(Point(x: 25, y: 40), space: .points),
            ])
        XCTAssertEqual(skipped.count, 1)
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
