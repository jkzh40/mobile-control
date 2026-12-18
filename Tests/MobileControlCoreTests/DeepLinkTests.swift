import MobileControlKit
import XCTest

@testable import MobileControlCore

final class DeepLinkTests: XCTestCase {
    private let crash = CrashSummary(
        file: "App-2026-12-17-213746.ips", process: "App", time: nil, exception: "EXC_BREAKPOINT", signal: "SIGTRAP",
        reason: nil, frames: [])

    private func link() -> DeepLinkResult {
        DeepLinkResult(url: "app://item", front: ["App"], appInFront: true, crashed: false)
    }

    private func settingsTree() throws -> ElementNode {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/settings-general.json")
        return try JSONDecoder().decode(ElementNode.self, from: Data(contentsOf: file))
    }

    /// An app that crashes after its screen settles often does so during the audit.
    func testCrashDuringTheAuditIsACrashNotAnAuditIssue() throws {
        var audit = StepResult(
            id: "audit", action: "audit", status: .failed, seconds: 1,
            error: "App crashed\nthe app exited during the step", output: nil, appState: .notRunning, appExited: true)
        audit.crash = crash
        var link = link()
        link.recordRead([
            StepResult(id: "tree", action: "tree", status: .ok, seconds: 1, output: .tree(try settingsTree())), audit,
        ])
        XCTAssertTrue(link.crashed)
        XCTAssertEqual(link.crash, crash)
        XCTAssertNil(link.audit)
        XCTAssertNil(link.error)
        XCTAssertEqual(link.titles, ["General"])
    }

    func testCrashBeforeTheOpenEndedIsLookedUp() {
        var link = DeepLinkResult(url: "app://crash", front: [], appInFront: false, crashed: false)
        link.recordOpen([
            StepResult(
                id: "openURL", action: "openURL", status: .ok, seconds: 1, output: .text(Output.springBoardName),
                appState: .notRunning),
            StepResult(
                id: "waitScreen", action: "waitScreen", status: .ok, seconds: 1, output: nil, appState: .notRunning),
            StepResult(
                id: "screenshot", action: "screenshot", status: .failed, seconds: 1, error: "not running",
                output: nil, appState: .notRunning),
        ]) { crash }
        XCTAssertTrue(link.crashed)
        XCTAssertEqual(link.crash, crash)
        XCTAssertNil(link.error)
    }

    func testOtherAppCountsOnlyLinksThatOpenedWithoutFailing() {
        var safari = DeepLinkResult(url: "https://example.com", front: ["Safari"], appInFront: false, crashed: false)
        safari.findings = ["Safari came forward, not com.example"]
        var failed = DeepLinkResult(url: "nosuchscheme://x", front: ["SpringBoard"], appInFront: false, crashed: false)
        failed.error = "openURL: error 115"
        let crashed = DeepLinkResult(url: "app://crash", front: ["SpringBoard"], appInFront: false, crashed: true)
        let report = DeepLinkReport(
            device: "device", bundleIdentifier: "com.example", report: "report.json",
            links: [safari, failed, crashed, link()])
        XCTAssertEqual(report.otherApp, 1)
        XCTAssertEqual(report.failed, 1)
        XCTAssertEqual(report.crashed, 1)
        XCTAssertFalse(report.succeeded)
    }
}
