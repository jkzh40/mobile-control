import Foundation
import MobileControlCore
import MobileControlKit
import XCTest

final class JUnitReportTests: XCTestCase {
    /// A CI job counts failures by element: a failure per failed step, and
    /// none for a skipped one.
    func testAReportWithOneFailedStepHasOneFailure() throws {
        var failed = StepResult(
            id: "submit", action: "tap", status: .failed, seconds: 1, error: "no <button>", output: nil)
        failed.context = FailureDetails(screenshot: "/run/03-submit-context.png")
        let report = Report(
            device: "D", artifacts: URL(fileURLWithPath: "/run"),
            results: [
                StepResult(id: "launch", action: "launch", status: .ok, seconds: 2, output: nil),
                StepResult(id: "sheet", action: "tap", status: .skipped, seconds: 1, error: "none", output: nil),
                failed,
            ], finally: [StepResult(id: "undo", action: "clearLocation", status: .ok, seconds: 0, output: nil)],
            videos: [])

        let xml = JUnitReport.xml([(name: "login.json", report: report)])

        XCTAssertEqual(xml.components(separatedBy: "<failure ").count - 1, 1)
        XCTAssertEqual(xml.components(separatedBy: "<testcase ").count - 1, 4)
        XCTAssertTrue(xml.contains(#"<failure message="no &lt;button&gt;" type="tap">"#), xml)
        XCTAssertTrue(xml.contains("/run/03-submit-context.png"), xml)
        XCTAssertNoThrow(try XMLDocument(xmlString: xml))
    }

    /// Steps of a run with devices share a suite, so a testcase names its
    /// device.
    func testATestcaseOfARunWithDevicesNamesItsDevice() {
        var result = StepResult(id: "send", action: "tap", status: .ok, seconds: 1, output: nil)
        result.device = "sender"
        let report = Report(devices: ["sender": "PAD"], artifacts: URL(fileURLWithPath: "/run"), results: [result])

        let xml = JUnitReport.xml([(name: "message.json", report: report)])

        XCTAssertTrue(xml.contains(#"<testcase name="sender: send""#), xml)
    }
}
