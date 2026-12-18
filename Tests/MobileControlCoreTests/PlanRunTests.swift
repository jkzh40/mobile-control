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

        let (results, finally) = try planned.play { _, step in
            played.append(step.id ?? "")
            return result(step, step.id?.hasSuffix("fails") == true ? .failed : .ok)
        }

        XCTAssertEqual(played, ["ok", "fails", "undo-fails", "undo"])
        XCTAssertEqual(results.map(\.status), [.ok, .failed])
        XCTAssertEqual(finally.map(\.status), [.failed, .ok])

        played = []
        XCTAssertThrowsError(
            try planned.play { _, step in
                played.append(step.id ?? "")
                if step.id == "fails" { throw Broken() }
                return result(step, .ok)
            }
        ) { XCTAssertTrue($0 is Broken) }
        XCTAssertEqual(played, ["ok", "fails", "undo-fails", "undo"])
    }

    /// An agent's report leaves out the prologue that set up the app, unless
    /// it failed, since its error explains the run's, or found that the app
    /// had exited, which the agent must see.
    func testTheReportForAnAgentLeavesOutThePrologueStepsThatSucceeded() throws {
        let steps = Plan.steps([.screenshot], on: "com.example.app")
        let planned = PlanRun(steps: steps)
        let failedStart = try planned.play { _, step in
            result(step, step.isPrologue && step.id != "idle-waits" ? .failed : .ok)
        }
        let played = try planned.play { _, step in result(step, .ok) }
        let afterExit = try planned.play { _, step in
            var played = result(step, .ok)
            if step.command.action == "activate" { played.appExited = true }
            return played
        }
        func report(_ results: [StepResult]) -> Report {
            Report(device: "d", artifacts: URL(fileURLWithPath: "/tmp"), results: results, videos: [])
        }

        XCTAssertEqual(report(played.results).compacted().results.map(\.action), ["screenshot"])
        XCTAssertEqual(report(failedStart.results).compacted().results.map(\.action), ["activate"])
        XCTAssertEqual(report(afterExit.results).compacted().results.map(\.action), ["activate", "screenshot"])
    }

    /// Fails if a run stopped by a signal skips its finally steps, or plays
    /// on past the step boundary.
    func testASignalStopsTheRunAtTheNextStepAndPlaysTheFinallySteps() throws {
        let planned = PlanRun(
            steps: [Step(id: "rotate", .screenshot), Step(id: "next", .screenshot)],
            finally: [Step(id: "undo", .clearLocation)])
        var played: [String] = []
        var signal: Int32?

        XCTAssertThrowsError(
            try planned.play(
                attempt: { _, step in
                    played.append(step.id ?? "")
                    if step.id == "rotate" { signal = SIGTERM }
                    return result(step, .ok)
                }, stopRequested: { signal })
        ) { XCTAssertEqual(($0 as? RunStopped)?.before, "next") }
        XCTAssertEqual(played, ["rotate", "undo"])
    }

    /// Fails if a secret's value reaches a result's strings, if a value that
    /// holds another secret goes only in part, or if a variable that is not
    /// secret goes too.
    func testAResultShowsASecretsValueAsItsName() throws {
        let planned = PlanRun(
            steps: [], variables: ["PIN": "42", "PASSWORD": "x42y", "EMAIL": "ada@example.com"],
            secrets: ["PIN", "PASSWORD"])
        var typed = result(Step(id: "type", .screenshot), .failed)
        typed.error = "no element label=x42y"
        typed.output = .compactTree(#"e1 textField ="ada@example.com, x42y, 42""#)

        let redacted = try planned.redacting(typed)

        XCTAssertEqual(redacted.error, "no element label=${PASSWORD}")
        XCTAssertEqual(redacted.output, .compactTree(#"e1 textField ="ada@example.com, ${PASSWORD}, ${PIN}""#))
    }

    /// Fails if a secret's value stays where a HAR file holds it encoded: in
    /// a URL, a form body or a JSON string.
    func testAHARShowsAnEncodedSecretAsItsName() {
        let planned = PlanRun(steps: [], variables: ["TOKEN": #"p@ss w"rd/1"#], secrets: ["TOKEN"])
        let har =
            #"{"url":"https://example.com/?token=p@ss%20w%22rd/1","text":"token=p%40ss+w%22rd%2F1","#
            + #""value":"p@ss w\"rd/1","escaped":"p@ss w\"rd\/1"}"#

        XCTAssertEqual(
            planned.redacting(har),
            #"{"url":"https://example.com/?token=${TOKEN}","text":"token=${TOKEN}","#
                + #""value":"${TOKEN}","escaped":"${TOKEN}"}"#)
    }

    /// Fails if a type step whose filled text holds a secret's value among
    /// other text goes to the runner unredacted, so XCTest logs the value,
    /// or if text with no secret is redacted.
    func testATypeStepIsRedactedWhenItsTextHoldsASecret() {
        let planned = PlanRun(steps: [], variables: ["PIN": "42", "EMAIL": "ada@example.com"], secrets: ["PIN"])

        XCTAssertTrue(planned.typesSecret(Step(.type(nil, text: "pin 42\n"))))
        XCTAssertFalse(planned.typesSecret(Step(.type(nil, text: "ada@example.com"))))
    }

    /// Fails if a run with a secret can be recorded, which keeps the value
    /// in the video.
    func testARunWithASecretCannotBeRecorded() {
        XCTAssertThrowsError(try PlanRun(steps: [], variables: ["PIN": "42"], secrets: ["PIN"]).checkRecordable())
    }

    /// Fails if a run with a secret can write a console file, which keeps
    /// what the app prints, or if a run without one cannot, or if a run
    /// whose first step relaunches the app without console cannot.
    func testARunWithASecretCannotLaunchWithConsoleOrRunBesideAConsole() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        var session = SessionRecord(
            device: DiscoveredDevice(
                name: "Sim", identifier: "SIM", kind: .simulator, available: true, operatingSystemVersion: "27"),
            host: "127.0.0.1", port: 1, token: "t", pid: getpid(), directory: directory, started: Date())
        let console = [Step(.launch(Launch(bundleIdentifier: "a", console: true)))]
        let secret = PlanRun(steps: [], variables: ["PIN": "42"], secrets: ["PIN"])

        XCTAssertThrowsError(try StepRunner.checkConsoles(secret, written: console, session: session))
        XCTAssertNoThrow(try StepRunner.checkConsoles(PlanRun(steps: []), written: console, session: session))
        XCTAssertNoThrow(try StepRunner.checkConsoles(secret, written: [], session: session))
        session.consoles["a"] = getpid()
        XCTAssertThrowsError(try StepRunner.checkConsoles(secret, written: [], session: session))
        let relaunch = [Step(.launch(Launch(bundleIdentifier: "a")))]
        XCTAssertEqual(try StepRunner.checkConsoles(secret, written: relaunch, session: session), "a")
        let other = [Step(.launch(Launch(bundleIdentifier: "b")))]
        XCTAssertThrowsError(try StepRunner.checkConsoles(secret, written: other, session: session))
    }

    /// Fails if optional is ignored, which stops the plan at a sheet that
    /// shows only sometimes.
    func testAnOptionalStepThatFailsDoesNotStopThePlan() throws {
        let planned = PlanRun(steps: [
            Step(id: "whats-new", .screenshot, optional: true), Step(id: "next", .screenshot),
        ])

        let (results, _) = try planned.play { _, step in result(step, step.id == "whats-new" ? .failed : .ok) }

        XCTAssertEqual(results.map(\.status), [.skipped, .ok])
    }

    /// A retry plays again until the step succeeds, and reports the errors
    /// before. A failure whose action ran is not played again: a tap would
    /// land twice.
    func testARetryPlaysAgainOnlyWhileTheActionDidNotRun() throws {
        let tap = Command.tap(ElementQuery(ElementSelector(identifier: "go")))
        let planned = PlanRun(steps: [
            Step(id: "flaky", tap, retry: Retry(times: 3, delay: 0)),
            Step(id: "ran", tap, retry: Retry(times: 3, delay: 0)),
        ])
        var attempts: [String: Int] = [:]

        let (results, _) = try planned.play { _, step in
            attempts[step.id ?? "", default: 0] += 1
            var failed = result(step, .failed)
            failed.error = "attempt \(attempts[step.id ?? ""] ?? 0)"
            if step.id == "ran" { failed.performed = true }
            return step.id == "flaky" && attempts["flaky"] == 3 ? result(step, .ok) : failed
        }

        XCTAssertEqual(attempts, ["flaky": 3, "ran": 1])
        XCTAssertEqual(results.map(\.status), [.ok, .failed])
        XCTAssertEqual(results[0].attempts, ["attempt 1", "attempt 2"])
        XCTAssertNil(results[1].attempts)
    }

    /// Fails if a whenUnchanged retry ignores a tap that ran and changed
    /// nothing, or repeats one whose changes show it took effect or did not
    /// settle, or whose hint names the controls it missed.
    func testAWhenUnchangedRetryPlaysATapAgainOnlyWhileItChangedNothing() throws {
        let tap = Command.tap(ElementQuery(ElementSelector(identifier: "go")))
        let retry = Retry(times: 3, delay: 0, whenUnchanged: true)
        let planned = PlanRun(steps: [
            Step(id: "ignored", tap, retry: retry), Step(id: "moving", tap, retry: retry),
            Step(id: "plain", tap, retry: Retry(times: 3, delay: 0)), Step(id: "hinted", tap, retry: retry),
        ])
        var attempts: [String: Int] = [:]

        let (results, _) = try planned.play { _, step in
            attempts[step.id ?? "", default: 0] += 1
            var played = result(step, .ok)
            let unchanged = ScreenChanges(added: [], removed: [], settled: true)
            if step.id == "hinted" { played.hint = "nothing changed. e1 cell holds enabled controls: e2 button" }
            switch step.id {
            case "ignored" where attempts["ignored"] == 2:
                played.changes = ScreenChanges(added: ["e1 navigationBar #About"], removed: [], settled: true)
            case "moving": played.changes = ScreenChanges(added: [], removed: [], settled: false)
            default: played.changes = unchanged
            }
            return played
        }

        XCTAssertEqual(attempts, ["ignored": 2, "moving": 1, "plain": 1, "hinted": 1])
        XCTAssertEqual(results.map(\.status), [.ok, .ok, .ok, .ok])
        XCTAssertEqual(results[0].attempts, ["the tap ran and changed nothing"])
        XCTAssertNil(results[1].attempts)
    }

    /// Fails if a whenUnchanged retry runs without the changes that decide it.
    func testAWhenUnchangedRetryWithoutChangesFailsBeforeItRuns() throws {
        func plan(reportsChanges: Bool) throws -> Plan {
            try JSONDecoder().decode(
                Plan.self,
                from: Data(
                    #"""
                    {"version": 25, "bundleIdentifier": "a", "reportsChanges": \#(reportsChanges), "commands": [
                      {"action": "tap", "selector": {"label": "Go"}, "retry": {"times": 1, "whenUnchanged": true}}]}
                    """#.utf8))
        }

        XCTAssertThrowsError(try plan(reportsChanges: false).run(variables: [:])) {
            XCTAssertTrue("\($0)".contains("reportsChanges"), "\($0)")
        }
        XCTAssertNoThrow(try plan(reportsChanges: true).run(variables: [:]))
    }

    private func write(_ json: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: file)
    }

    /// A called plan's steps play in place, named under the call, with the
    /// call's values for its variables and the caller's for the rest.
    func testACalledPlansStepsPlayInPlaceUnderTheCallsId() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try write(
            #"""
            {"version": 25, "bundleIdentifier": "a", "commands": [
              {"id": "email", "action": "type", "text": "${EMAIL}"},
              {"id": "password", "action": "type", "text": "${PASSWORD}"}]}
            """#, to: root.appending(path: "flows/login.json"))
        let main = root.appending(path: "main.json")
        try write(
            #"""
            {"version": 25, "bundleIdentifier": "a", "initialState": "none", "commands": [
              {"id": "login", "action": "runPlan", "path": "flows/login.json", "variables": {"EMAIL": "${USER}"}}]}
            """#, to: main)

        let planned = try Plan.read(main).run(variables: ["USER": "ada", "PASSWORD": "pw", "HOME": "/"], file: main)

        XCTAssertEqual(
            planned.steps.map(\.id), ["target", "idle-waits", "login/activate", "login/email", "login/password"])
        XCTAssertEqual(planned.steps[3].command, .type(nil, text: "${USER}"), "the journal keeps the caller's name")
        XCTAssertEqual(try planned.playing(planned.steps[3]).command, .type(nil, text: "ada"))
        XCTAssertEqual(try planned.playing(planned.steps[4]).command, .type(nil, text: "pw"))
        XCTAssertEqual(planned.variables, ["USER": "ada", "PASSWORD": "pw"])
    }

    /// A template file sits beside its plan. The run plays the template
    /// it reads, and the journal keeps the step with the file's path.
    func testAnAssertTreeReadsItsTemplateFromThePlansDirectoryAsItPlays() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("application\n cell \"${SECTION}\"\n", to: root.appending(path: "screens/general.template"))
        let main = root.appending(path: "main.json")
        try write(
            #"""
            {"version": 25, "bundleIdentifier": "a", "commands": [
              {"id": "general", "action": "assertTree", "path": "screens/${SCREEN}.template", "timeout": 2}]}
            """#, to: main)

        let planned = try Plan.read(main).run(variables: ["SCREEN": "general"], file: main)
        let written = planned.steps[2]

        XCTAssertEqual(written.command, .assertTree(.path(root.path + "/screens/${SCREEN}.template"), timeout: 2))
        XCTAssertEqual(
            try StepRunner.prepared(written, planned: planned).command,
            .assertTree(.template(try TreeTemplate("application\n cell \"${SECTION}\"\n")), timeout: 2))
    }

    /// Fails if a call to a plan on another app leaves the caller's later
    /// steps on that app.
    func testACallToAPlanOnAnotherAppEndsWithATargetOfTheCallersApp() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try write(
            #"{"version": 25, "bundleIdentifier": "b", "commands": [{"id": "allow", "action": "tap", "selector": {"label": "Allow"}}]}"#,
            to: root.appending(path: "other.json"))
        let main = root.appending(path: "main.json")
        try write(
            #"""
            {"version": 25, "bundleIdentifier": "a", "commands": [
              {"id": "sign-in", "action": "runPlan", "path": "other.json"},
              {"id": "done", "action": "tap", "selector": {"label": "Done"}}]}
            """#, to: main)

        let steps = try Plan.read(main).run(variables: [:], file: main).steps

        XCTAssertEqual(
            steps.map(\.id), ["activate", "idle-waits", "sign-in/activate", "sign-in/allow", "sign-in/return", "done"])
        XCTAssertEqual(steps[4].command, .target(bundleIdentifier: "a"))
    }

    func testAPlanThatRunsItselfFailsBeforeItRuns() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, other) in [("a", "b"), ("b", "a")] {
            try write(
                #"{"version": 25, "bundleIdentifier": "x", "commands": [{"action": "runPlan", "path": "\#(other).json"}]}"#,
                to: root.appending(path: "\(name).json"))
        }
        let a = root.appending(path: "a.json")

        XCTAssertThrowsError(try Plan.read(a).run(variables: [:], file: a)) {
            XCTAssertTrue("\($0)".contains("runs itself"), "\($0)")
        }
    }

    /// Fails if a sweep's combination misses the launch, sets the device up
    /// at another point, reads another language, or compares every
    /// combination with one baseline.
    func testASweepSetsEachCombinationUpAroundTheLaunch() throws {
        let plan = Plan(
            bundleIdentifier: "a", initialState: .launch, launchArguments: ["-x"],
            commands: [
                Step(id: "layout", .assertLayout(LayoutAssertion())),
                Step(id: "home", .assertScreen(ScreenAssertion(path: "/plans/baselines/home.png"))),
            ])
        var combination = MatrixCombination()
        combination.locale = "de_DE"
        combination.appearance = .dark
        combination.contentSize = .extraLarge

        let swept = try plan.run(variables: [:]).sweeping(combination, simulator: true)

        XCTAssertEqual(
            swept.steps.map { $0.id ?? "" },
            ["matrix-contentSize", "launch", "idle-waits", "matrix-appearance", "layout", "home"])
        guard case .launch(let launch) = swept.steps[1].command else { return XCTFail("no launch") }
        XCTAssertEqual(launch.arguments, ["-x"] + combination.launchArguments)
        guard case .assertLayout(let layout) = swept.steps[4].command,
            case .assertScreen(let baseline) = swept.steps[5].command
        else { return XCTFail("the checks changed") }
        XCTAssertEqual(layout.reading.languages, ["de-DE", "en-US"])
        XCTAssertEqual(baseline.path, "/plans/baselines/de_DE-dark-extra-large/home.png")
        XCTAssertEqual(
            try plan.run(variables: [:]).sweeping(combination, simulator: false).steps.first?.id, "launch")
    }

    /// Fails if a locale reaches a plan that keeps its running app, which
    /// would play in the language it already shows.
    func testASweepWithLaunchArgumentsNeedsALaunch() throws {
        var combination = MatrixCombination()
        combination.pseudo = .doubleLength
        let plan = Plan(bundleIdentifier: "a", commands: [Step(.screenshot)])
        XCTAssertThrowsError(try plan.run(variables: [:]).sweeping(combination, simulator: false))
        combination = MatrixCombination()
        combination.orientation = .landscapeLeft
        XCTAssertEqual(
            try plan.run(variables: [:]).sweeping(combination, simulator: false).steps.map { $0.id ?? "" },
            ["activate", "idle-waits", "matrix-orientation", "1-screenshot"])
    }
}
