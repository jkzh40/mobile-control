import Foundation
import MobileControlKit
import XCTest

@testable import MobileControlCore

final class PlanRunTests: XCTestCase {
    private struct Broken: Error {}

    private func result(_ step: Step, _ status: StepResult.Status) -> StepResult {
        StepResult(id: step.id ?? "", action: step.command.action, status: status, seconds: 0, output: nil)
    }

    /// Fails if a failed step, or a step that throws, skips the cleanup.
    func testTheFinallyStepsPlayAfterAFailedOrBrokenStep() throws {
        let planned = PlanRun(
            steps: [Step(id: "ok", .screenshot), Step(id: "fails", .screenshot), Step(id: "never", .screenshot)],
            finally: [Step(id: "undo-fails", .clearLocation), Step(id: "undo", .appearance(.light))])
        var played: [String] = []

        let (results, finally) = try planned.play { step in
            played.append(step.id ?? "")
            return result(step, step.id?.hasSuffix("fails") == true ? .failed : .ok)
        }

        XCTAssertEqual(played, ["ok", "fails", "undo-fails", "undo"])
        XCTAssertEqual(results.map(\.status), [.ok, .failed])
        XCTAssertEqual(finally.map(\.status), [.failed, .ok])

        played = []
        XCTAssertThrowsError(
            try planned.play { step in
                played.append(step.id ?? "")
                if step.id == "fails" { throw Broken() }
                return result(step, .ok)
            }
        ) { XCTAssertTrue($0 is Broken) }
        XCTAssertEqual(played, ["ok", "fails", "undo-fails", "undo"])
    }
}
