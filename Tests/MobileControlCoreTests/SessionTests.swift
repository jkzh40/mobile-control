import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import Network
import UniformTypeIdentifiers
import XCTest

@testable import MobileControlCore

final class SessionTests: XCTestCase {
    private let phone = DiscoveredDevice(
        name: "Phone", identifier: "PHONE-1", kind: .physical, available: true, operatingSystemVersion: "27.0")
    private let pad = DiscoveredDevice(
        name: "Pad", identifier: "PAD-1", kind: .physical, available: true, operatingSystemVersion: "27.0")

    /// A command without --device acts where the one session runs, not on a
    /// configured device that would start a second session.
    func testTheOneSessionChoosesTheDeviceOverTheConfiguredOne() throws {
        XCTAssertEqual(try Automation.sessionDevice(configured: "PAD-1", sessions: [phone]), phone)
        XCTAssertNil(try Automation.sessionDevice(configured: "PAD-1", sessions: []))
    }

    func testAmongSessionsTheConfiguredDeviceChoosesOrTheCommandFails() throws {
        XCTAssertEqual(try Automation.sessionDevice(configured: "Pad", sessions: [phone, pad]), pad)
        XCTAssertThrowsError(try Automation.sessionDevice(configured: nil, sessions: [phone, pad]))
        XCTAssertThrowsError(try Automation.sessionDevice(configured: "OTHER", sessions: [phone, pad]))
    }

    /// A session's xcodebuild that ended stays a zombie while the process
    /// that started it, such as the MCP server, runs. Another process's stop
    /// must see it as ended, not wait for it.
    func testAZombieOfAnotherProcessIsNotRunning() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "zombie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appending(path: "log")
        // sleep never reaps the finished true, which the shell started.
        let parent = try ProcessRunner.spawnDetached(
            ["sh", "-c", "true & echo $!; exec sleep 5"], currentDirectory: directory, log: log)
        defer { kill(parent, SIGKILL) }
        var child: pid_t?
        let deadline = Date().addingTimeInterval(5)
        while child == nil, Date() < deadline {
            child = (try? String(contentsOf: log, encoding: .utf8)).flatMap {
                pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let zombie = try XCTUnwrap(child)
        XCTAssertTrue(ProcessRunner.waitForExit(zombie, timeout: 2))
        XCTAssertTrue(ProcessRunner.isRunning(parent))
    }

    /// The runner reads its port and token from the test target's environment.
    /// Xcode nests the target differently by .xctestrun format version.
    func testTheTestRunFileGivesTheRunnerItsEnvironmentAtAnyDepth() throws {
        let source: [String: Any] = [
            "TestConfigurations": [
                [
                    "TestTargets": [
                        ["BlueprintName": "MobileControlRunner", "EnvironmentVariables": ["KEPT": "1"]],
                        ["BlueprintName": "Other"],
                    ]
                ]
            ]
        ]
        let (patched, count) = TestRunFile.patch(source, environment: ["PORT": "5"])

        XCTAssertEqual(count, 1)
        let targets = try XCTUnwrap(
            ((patched as? [String: Any])?["TestConfigurations"] as? [[String: Any]])?.first?["TestTargets"]
                as? [[String: Any]])
        XCTAssertEqual(targets[0]["EnvironmentVariables"] as? [String: String], ["KEPT": "1", "PORT": "5"])
        XCTAssertNil(targets[1]["EnvironmentVariables"])
    }

    /// Fails if a record an older version wrote blocks its device after its
    /// xcodebuild ended, or if one unreadable record of a running process
    /// hides the other sessions from all().
    func testAnUnreadableSessionRecordGoesOnceItsProcessEnds() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let running = ProcessInfo.processInfo.processIdentifier
        for (device, pid) in [("ENDED", ended.processIdentifier), ("RUNNING", running)] {
            try Data(#"{"pid": \#(pid), "installedApps": []}"#.utf8).write(
                to: directory.appending(path: "\(device).json"))
        }
        let store = SessionStore(directory: directory)

        XCTAssertNil(try store.session(for: "ENDED"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "ENDED.json").path))
        XCTAssertThrowsError(try store.session(for: "RUNNING")) {
            XCTAssertTrue($0.localizedDescription.contains("it goes once process \(running) ends"), "\($0)")
        }
        XCTAssertEqual(try store.all().count, 0)
    }

    /// Through a real socket: the steps go in order, the files land under names
    /// in step order, and the run ends at the first failed step.
    func testStepsRunInOrderAndStopAtTheFirstFailure() throws {
        let runner = try FakeRunner { step in
            switch step.command {
            case .screenshot:
                StepResult(
                    id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0,
                    output: .artifact(Artifact(fileExtension: "png", data: Data(step.id!.utf8))))
            case .button(.home):
                StepResult(id: step.id ?? "", action: "button", status: .failed, seconds: 0, error: "no", output: nil)
            default:
                StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let artifacts = root.appending(path: "run")
        let session = runner.session(directory: root)

        let results = try StepRunner(
            session: session, store: SessionStore(directory: root), artifacts: artifacts,
            standIns: StandInLibraries(root: root)
        ).run(
            PlanRun(steps: [
                Step(id: "first", .screenshot), Step(id: "second", .screenshot), Step(id: "fails", .button(.home)),
                Step(id: "never", .screenshot),
            ])
        ).results

        XCTAssertEqual(results.map(\.id), ["first", "second", "fails"])
        XCTAssertEqual(runner.received.map(\.id), ["first", "second", "fails"])
        XCTAssertEqual(try String(contentsOf: artifacts.appending(path: "01-first.png"), encoding: .utf8), "first")
        XCTAssertEqual(try String(contentsOf: artifacts.appending(path: "02-second.png"), encoding: .utf8), "second")
        guard case .artifact(let artifact) = results[0].output else { return XCTFail("no artifact") }
        XCTAssertNil(artifact.data)
        XCTAssertEqual(artifact.path, artifacts.appending(path: "01-first.png").path)
        XCTAssertEqual(try session.journal.entries().compactMap(\.result?.id), ["first", "second", "fails"])
    }
}

extension SessionTests {
    /// Fails when a step plays on another device's runner, out of the plan's
    /// order, or when a journal lacks what an export of the whole run from
    /// it needs.
    func testAPlanWithDevicesPlaysInOrderAcrossSessionsAndExportsFromEither() throws {
        let played = Locked<[String]>([])
        func runner(_ name: String) throws -> FakeRunner {
            try FakeRunner { step in
                played.modify { $0.append("\(name) \(step.id ?? "")") }
                return StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
            }
        }
        let sender = try runner("sender")
        let receiver = try runner("receiver")
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root.appending(path: "sessions"))
        let artifacts = root.appending(path: "run")
        func label(_ text: String) -> ElementQuery { ElementQuery(ElementSelector(label: text)) }
        let plan = Plan(
            bundleIdentifier: "com.example.app", initialState: .none,
            commands: [
                Step(id: "send", .tap(label("Send")), device: "sender"),
                Step(id: "arrives", .wait(label("Hello")), device: "receiver"),
                Step(id: "done", .tap(label("Done")), device: "sender"),
            ], finally: [Step(id: "close", .tap(label("Close")), device: "receiver")],
            devices: ["sender": "Jack's iPad", "receiver": "iPhone 17"])
        let senderSession = sender.session(directory: root.appending(path: "sender"))
        let receiverSession = receiver.session(directory: root.appending(path: "receiver"))
        for session in [senderSession, receiverSession] {
            try FileManager.default.createDirectory(at: session.directory, withIntermediateDirectories: true)
        }

        let results = try StepRunner.run(
            try plan.run(variables: [:]),
            on: [
                "sender": StepRunner(
                    session: senderSession, store: store, artifacts: artifacts, standIns: StandInLibraries(root: root)),
                "receiver": StepRunner(
                    session: receiverSession, store: store, artifacts: artifacts, standIns: StandInLibraries(root: root)
                ),
            ])

        XCTAssertEqual(
            played.get(),
            [
                "receiver receiver/target", "receiver receiver/idle-waits", "sender sender/target",
                "sender sender/idle-waits", "sender send", "receiver arrives", "sender done", "receiver close",
            ])
        XCTAssertEqual(
            (results.results + results.finally).map { "\($0.device ?? "-") \($0.id)" }, played.get())
        XCTAssertEqual(
            try receiverSession.journal.entries().compactMap(\.result?.id),
            ["receiver/target", "receiver/idle-waits", "arrives", "close"])
        for session in [senderSession, receiverSession] {
            let file = root.appending(path: "\(session.directory.lastPathComponent).json")
            _ = try JournalExport.writePlan(try session.journal.entries(), range: .lastRun, to: file)
            let exported = try Plan.read(file)
            XCTAssertEqual(exported.devices, plan.devices)
            XCTAssertEqual(
                exported.commands.map { "\($0.device ?? "-") \($0.command.action)" },
                ["sender tap", "receiver wait", "sender tap", "receiver tap"])
        }

        _ = try StepRunner(
            session: senderSession, store: store, artifacts: artifacts, standIns: StandInLibraries(root: root)
        ).run(
            PlanRun(steps: [Step(id: "again", .tap(label("Send")))]))
        let whole = root.appending(path: "whole.json")
        _ = try JournalExport.writePlan(try senderSession.journal.entries(), to: whole)
        let exported = try Plan.read(whole)
        XCTAssertEqual(exported.devices, [:])
        XCTAssertEqual(exported.commands.map(\.device), [nil, nil, nil])
    }

    /// An agent's next call after a failure is a tree, so the failure brings
    /// the interactive tree and the element the selector may have meant.
    func testAFailedTapReturnsTheInteractiveTreeAsContext() throws {
        func node(_ type: String, _ ref: String, id: String, _ children: [ElementNode] = []) -> ElementNode {
            ElementNode(
                type: type, identifier: id, label: "", title: "", value: nil, placeholder: nil, enabled: true,
                selected: false, frame: Frame(x: 0, y: 0, width: 10, height: 10), children: children, ref: ref)
        }
        let tree = node(
            "application", "e1", id: "", [node("other", "e2", id: "save"), node("button", "e3", id: "cancel")])
        let runner = try FakeRunner { step in
            var result = StepResult(
                id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
            result.appState = .runningForeground
            switch step.command {
            case .tap:
                result.status = .failed
                result.error = "no element type=button, identifier=save within 5.0 s"
            case .tree: result.output = .tree(tree)
            default: break
            }
            return result
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let tap = Command.tap(ElementQuery(ElementSelector(type: .button, identifier: "save")))
        let stepRunner = StepRunner(
            session: runner.session(directory: root), store: SessionStore(directory: root),
            artifacts: root.appending(path: "run"), standIns: StandInLibraries(root: root))

        let withContext = try stepRunner.run(PlanRun(steps: [Step(id: "save", tap, failureContext: .tree)])).results
        let without = try stepRunner.run(PlanRun(steps: [Step(id: "save", tap, failureContext: FailureContext.none)]))
            .results

        let context = try XCTUnwrap(withContext.last?.context)
        XCTAssertEqual(context.tree?.contains("e3 button #cancel"), true)
        XCTAssertEqual(context.nearby, ["e2 other #save @0,0,10x10"])
        XCTAssertNil(without.last?.context)
    }

    /// Screen steps run on the Mac on the runner's screenshot, apply their
    /// thresholds, and reach the journal, so an export keeps a find.
    func testScreenStepsRunOnTheMacAndReachTheJournal() throws {
        let screen = try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 150, y: 100))
        let runner = try FakeRunner { step in
            StepResult(
                id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0,
                output: step.command == .screenshot ? .artifact(Artifact(fileExtension: "png", data: screen)) : nil)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let reference = root.appending(path: "glyph.png")
        try Self.png(width: 48, height: 48, glyphAt: .zero).write(to: reference)
        let session = SessionRecord(
            device: DiscoveredDevice(
                name: "fake", identifier: "FAKE", kind: .physical, available: true, operatingSystemVersion: "0"),
            host: "127.0.0.1", port: runner.port, token: FakeRunner.token, pid: getpid(), directory: root,
            started: Date())
        var find = ScreenSearch(reference: reference.path)
        find.space = .pixels
        var compare = ScreenComparison(reference: reference.path, region: Frame(x: 20, y: 200, width: 48, height: 48))
        compare.space = .pixels

        let results = try StepRunner(
            session: session, store: SessionStore(directory: root), artifacts: root.appending(path: "run"),
            standIns: StandInLibraries(root: root)
        ).run(
            PlanRun(steps: [
                Step(id: "target", .target(bundleIdentifier: "com.example.app")), Step(id: "find", .find(find)),
                Step(id: "compare", .compare(compare)),
            ])
        ).results

        XCTAssertEqual(results.map(\.status), [.ok, .ok, .failed])
        guard case .found(let found, _) = results[1].output, case .compared(let comparison, _) = results[2].output
        else { return XCTFail("no screen outputs") }
        XCTAssertEqual(found.matches.first?.element.frame.x ?? 0, 150, accuracy: 2)
        XCTAssertLessThan(comparison.score, 0.8)
        XCTAssertEqual(runner.received.map(\.command.action), ["target", "screenshot", "screenshot"])
        let plan = try JournalExport.plan(try session.journal.entries()).plan
        XCTAssertEqual(plan?.commands.map(\.command.action), ["target", "find"])
    }

    /// A tap on an image finds it on the Mac and taps the runner at its
    /// centre, in the screenshot's pixels.
    func testATapOnAnImageTapsTheRunnerAtTheMatchsCentre() throws {
        let screen = try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 150, y: 100))
        let runner = try FakeRunner { step in
            var result = StepResult(
                id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0,
                output: step.command == .screenshot ? .artifact(Artifact(fileExtension: "png", data: screen)) : nil)
            result.appState = .runningForeground
            return result
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let reference = root.appending(path: "glyph.png")
        try Self.png(width: 48, height: 48, glyphAt: .zero).write(to: reference)
        let tap = Command.tap(ElementQuery(ElementSelector(screen: ScreenTarget(image: reference.path))))

        let results = try StepRunner(
            session: runner.session(directory: root), store: SessionStore(directory: root),
            artifacts: root.appending(path: "run"), standIns: StandInLibraries(root: root)
        ).run(PlanRun(steps: [Step(id: "target", .target(bundleIdentifier: "com.example.app")), Step(id: "tap", tap)]))
            .results

        XCTAssertEqual(results.map(\.status), [.ok, .ok])
        XCTAssertEqual(runner.received.map(\.command.action), ["target", "screenshot", "tapAt"])
        guard case .tapAt(let point, .pixels)? = runner.received.last?.command else { return XCTFail("no tap") }
        XCTAssertEqual(point.x, 174, accuracy: 2)
        XCTAssertEqual(point.y, 124, accuracy: 2)
        let plan = try JournalExport.plan(try runner.session(directory: root).journal.entries()).plan
        XCTAssertEqual(
            plan?.commands.map(\.command), [.target(bundleIdentifier: "com.example.app"), tap],
            "the export keeps the selector, not the pixels")
    }

    /// The runner gets the value and the journal the name, so that a
    /// password stays out of the session's record.
    func testAVariableReachesTheRunnerFilledAndTheJournalAsWritten() throws {
        let runner = try FakeRunner { step in
            StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = runner.session(directory: root)
        let plan = Plan(
            bundleIdentifier: "com.example.app", initialState: .none,
            commands: [Step(id: "password", .type(nil, text: "${PASSWORD}"))])

        XCTAssertThrowsError(try plan.run(variables: ["OTHER": "x"]))
        _ = try StepRunner(
            session: session, store: SessionStore(directory: root), artifacts: root.appending(path: "run"),
            standIns: StandInLibraries(root: root)
        )
        .run(try plan.run(variables: ["PASSWORD": "hunter2"]))

        XCTAssertEqual(runner.received.last?.command, .type(nil, text: "hunter2"))
        XCTAssertEqual(try session.journal.entries().last?.step?.command, .type(nil, text: "${PASSWORD}"))
    }

    /// Fails when a capture keeps a secret's value in its tree, when the
    /// prologue gets a capture, or when a finally step loses its capture.
    func testEachStepsCaptureHidesSecretsAndSkipsThePrologue() throws {
        let screen = try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 20, y: 20))
        let tree = ElementNode(
            type: "application", identifier: "", label: "", title: "", value: nil, placeholder: nil, enabled: true,
            selected: false, frame: Frame(x: 0, y: 0, width: 150, height: 150),
            children: [
                ElementNode(
                    type: "textField", identifier: "code", label: "Code", title: "", value: "zebra7", placeholder: nil,
                    enabled: true, selected: false, frame: Frame(x: 10, y: 10, width: 100, height: 20), children: nil)
            ])
        let runner = try FakeRunner { step in
            let output: Output? =
                switch step.command {
                case .screenshot: .artifact(Artifact(fileExtension: "png", data: screen, scale: 2))
                case .tree: .tree(tree)
                default: nil
                }
            return StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: output)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let artifacts = root.appending(path: "run")
        var planned = PlanRun(
            steps: [
                Step(id: "launch", .target(bundleIdentifier: "com.example.app"), isPrologue: true),
                Step(id: "code", .type(nil, text: "${CODE}")),
            ],
            finally: [Step(id: "restore", .appearance(.light))], variables: ["CODE": "zebra7"], secrets: ["CODE"])
        planned.capturesEachStep = true

        _ = try StepRunner(
            session: runner.session(directory: root), store: SessionStore(directory: root), artifacts: artifacts,
            standIns: StandInLibraries(root: root)
        )
        .run(planned)

        let captures = try StepCapture.read(in: artifacts)
        XCTAssertEqual(captures.map(\.capture.id), ["code", "restore"])
        for name in captures.map(\.name) {
            let json = try String(
                contentsOf: artifacts.appending(path: name + StepCapture.suffix + ".json"), encoding: .utf8)
            XCTAssertFalse(json.contains("zebra7"), name)
            XCTAssertTrue(json.contains("${CODE}"), name)
        }
    }

    /// The runner's pixels carry the whole screen. The Mac writes the
    /// region's JPEG beside the step's files and keeps the screen out of the
    /// result. A step's reportsPixels reaches the runner.
    func testAnActionsPixelsBecomeTheRegionsJPEGBesideTheStepsFiles() throws {
        let screen = try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 20, y: 20))
        let runner = try FakeRunner { step in
            var result = StepResult(
                id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
            if step.reportsPixels != false {
                result.pixels = PixelChange(
                    region: Frame(x: 10, y: 20, width: 50, height: 40), share: 0.1,
                    screen: Artifact(fileExtension: "jpg", data: screen, scale: 2))
            }
            return result
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let artifacts = root.appending(path: "run")

        let results = try StepRunner(
            session: runner.session(directory: root), store: SessionStore(directory: root), artifacts: artifacts,
            standIns: StandInLibraries(root: root)
        )
        .run(
            PlanRun(steps: [
                Step(id: "pinch", .type(nil, text: "a")),
                Step(id: "quiet", .type(nil, text: "b"), reportsPixels: false),
            ])
        ).results

        XCTAssertEqual(runner.received.map(\.reportsPixels), [nil, false])
        let pixels = try XCTUnwrap(results[0].pixels)
        XCTAssertNil(pixels.screen)
        XCTAssertEqual(pixels.image, artifacts.appending(path: "01-pinch-pixels.jpg").path)
        let image = try XCTUnwrap(
            CGImageSourceCreateWithURL(URL(filePath: try XCTUnwrap(pixels.image)) as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, nil)
            })
        XCTAssertEqual([image.width, image.height], [100, 80])
        XCTAssertNil(results[1].pixels)
    }

    /// A second run in the session lists only the log error no earlier
    /// result listed, and the journal keeps every step's errors.
    func testLogErrorsAreListedOnceASessionAndJournaledInFull() throws {
        let runner = try FakeRunner { step in
            StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        // A device starts no log stream, so the steps read only the lines written here.
        let first = runner.session(directory: root, kind: .physical)
        let store = SessionStore(directory: root)
        let log = AppLog.file("com.example.app", session: first)
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        func write(_ messages: [String]) throws {
            let lines = messages.map { #"{"messageType":"Error","eventMessage":"\#($0)"}"# + "\n" }
            let handle = try FileHandle(forWritingTo: log)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(lines.joined().utf8))
            try handle.close()
        }
        let run = PlanRun(steps: [Step(id: "target", .target(bundleIdentifier: "com.example.app"))])
        FileManager.default.createFile(atPath: log.path, contents: nil)

        try write(["font missing", "font missing"])
        let firstResult = try StepRunner(
            session: first, store: store, artifacts: root.appending(path: "run-1"),
            standIns: StandInLibraries(root: root)
        )
        .run(run).results[0]
        try write(["font missing", "font missing", "token failed"])
        let second = try XCTUnwrap(store.session(for: first.device.identifier))
        let secondResult = try StepRunner(
            session: second, store: store, artifacts: root.appending(path: "run-2"),
            standIns: StandInLibraries(root: root)
        )
        .run(run).results[0]

        XCTAssertEqual(firstResult.logErrors?.map(\.message), ["font missing"])
        XCTAssertEqual(secondResult.logErrors?.map(\.message), ["token failed"])
        XCTAssertEqual(secondResult.logErrorsRepeated, 2)
        XCTAssertEqual(
            try first.journal.entries().compactMap { $0.logErrors?.map(\.message) },
            [["font missing"], ["font missing", "token failed"]])
    }

    /// A tap read from a screenshot does not land where the screen has since
    /// changed: it fails before the runner taps, and names the screen now.
    func testATapAtAPointThatChangedSinceItsScreenshotDoesNotTap() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let seen = root.appending(path: "seen.png")
        try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 150, y: 100)).write(to: seen)
        let moved = try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 150, y: 200))
        let runner = try FakeRunner { step in
            var result = StepResult(
                id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0,
                output: step.command == .screenshot
                    ? .artifact(Artifact(fileExtension: "png", data: moved, scale: 2)) : nil)
            result.appState = .runningForeground
            return result
        }
        let stepRunner = StepRunner(
            session: runner.session(directory: root), store: SessionStore(directory: root),
            artifacts: root.appending(path: "run"), standIns: StandInLibraries(root: root))
        func tap(_ x: Double, _ y: Double) -> Step {
            Step(
                id: "tap", .tapAt(Point(x: x, y: y), space: .points), failureContext: FailureContext.none,
                screenshot: seen.path)
        }

        // In points at 2 pixels a point: the glyph at 174,124 moved away, and
        // the empty corner at 270,270 shows as it did.
        let stale = try stepRunner.run(PlanRun(steps: [tap(87, 62)])).results
        let fresh = try stepRunner.run(PlanRun(steps: [tap(10, 10)])).results

        XCTAssertEqual(stale.map(\.status), [.failed])
        XCTAssertNil(stale[0].performed)
        XCTAssertEqual(stale[0].error?.contains(root.appending(path: "run/01-tap-now.png").path), true)
        XCTAssertEqual(fresh.map(\.status), [.ok])
        XCTAssertEqual(runner.received.map(\.command.action), ["screenshot", "screenshot", "tapAt"])
    }

    /// The baseline's lifecycle: a missing one is written and fails, the same
    /// screen passes, a change under an element's mask passes, a change
    /// elsewhere fails with the actual and diff images, an update rewrites
    /// the baseline and passes, and a mask that moved since passes.
    func testAnAssertScreenWritesItsBaselineThenComparesOutsideTheMasks() throws {
        // At 2 pixels a point, the clock covers pixels 200 to 248, and the glyph in it.
        let screen = Locked(try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 200, y: 200)))
        func tree(clock: Frame) -> ElementNode {
            ElementNode(
                type: "application", identifier: "", label: "", title: "", value: nil, placeholder: nil, enabled: true,
                selected: false, frame: Frame(x: 0, y: 0, width: 150, height: 150),
                children: [
                    ElementNode(
                        type: "other", identifier: "clock", label: "", title: "", value: nil, placeholder: nil,
                        enabled: true, selected: false, frame: clock, children: nil)
                ])
        }
        let currentTree = Locked(tree(clock: Frame(x: 100, y: 100, width: 24, height: 24)))
        let runner = try FakeRunner { step in
            let output: Output? =
                switch step.command {
                case .screenshot: .artifact(Artifact(fileExtension: "png", data: screen.get(), scale: 2))
                case .tree: .tree(currentTree.get())
                default: nil
                }
            return StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: output)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let baseline = root.appending(path: "baselines/home.png")
        var assertion = ScreenAssertion(path: baseline.path)
        assertion.mask = [.element(ElementSelector(identifier: "clock"))]
        let stepRunner = StepRunner(
            session: runner.session(directory: root), store: SessionStore(directory: root),
            artifacts: root.appending(path: "run"), standIns: StandInLibraries(root: root))
        func run(updatingBaselines: Bool = false) throws -> StepResult {
            var planned = PlanRun(steps: [Step(id: "home", .assertScreen(assertion))])
            planned.updatesBaselines = updatingBaselines
            return try XCTUnwrap(stepRunner.run(planned).results.last)
        }
        func comparison(_ result: StepResult) throws -> BaselineComparison {
            guard case .screenCompared(let comparison)? = result.output else { throw NoComparison() }
            return comparison
        }

        let missing = try run()
        XCTAssertEqual(missing.status, .failed)
        XCTAssertEqual(try comparison(missing).wroteBaseline, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: baseline.path))

        let same = try run()
        XCTAssertEqual(same.status, .ok)
        XCTAssertEqual(try comparison(same).differingPixels, 0)
        XCTAssertEqual(try comparison(same).comparedPixels, 300 * 300 - 48 * 48)

        screen.set(try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 205, y: 205)))
        XCTAssertEqual(try run().status, .ok, "the glyph moved under the mask")

        screen.set(try Self.png(width: 300, height: 300, glyphAt: CGPoint(x: 20, y: 20)))
        let changed = try run()
        XCTAssertEqual(changed.status, .failed)
        let files = try comparison(changed)
        let diff = try XCTUnwrap(files.diff)
        XCTAssertEqual(changed.error?.contains(diff), true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(files.actual)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: diff))

        let updated = try run(updatingBaselines: true)
        XCTAssertEqual(updated.status, .ok)
        XCTAssertEqual(try comparison(updated).wroteBaseline, true)
        XCTAssertEqual(try run().status, .ok)

        currentTree.set(tree(clock: Frame(x: 0, y: 100, width: 30, height: 24)))
        XCTAssertEqual(try run().status, .ok, "the clock's old frame, filled in the baseline, is left out")
    }

    private struct NoComparison: Error {}

    /// A grey PNG with an asymmetric dark glyph, 48 pixels square, at origin
    /// from the top left.
    private static func png(width: Int, height: Int, glyphAt origin: CGPoint) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.85, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let y = CGFloat(height) - origin.y - 48
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(CGRect(x: origin.x + 6, y: y + 6, width: 10, height: 36))
        context.fillEllipse(in: CGRect(x: origin.x + 24, y: y + 26, width: 16, height: 16))
        context.fill(CGRect(x: origin.x + 22, y: y + 6, width: 20, height: 8))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

/// Answers requests on a localhost port as the runner does, with a step
/// handler in place of XCUITest.
private final class FakeRunner: @unchecked Sendable {
    static let token = "secret"
    private let listener: NWListener
    private let recorder = Recorder()
    let port: UInt16

    /// A session on a simulator whose runner is this one, and whose
    /// xcodebuild is the test process, which runs.
    func session(directory: URL, kind: DeviceKind = .simulator) -> SessionRecord {
        SessionRecord(
            device: DiscoveredDevice(
                name: "fake", identifier: "FAKE", kind: kind, available: true, operatingSystemVersion: "0"),
            host: "127.0.0.1", port: port, token: Self.token, pid: getpid(), directory: directory, started: Date())
    }
    var received: [Step] { recorder.steps }

    init(answer: @escaping @Sendable (Step) -> StepResult) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        let recorder = recorder
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, _ in
                var buffer = data ?? Data()
                guard let line = LineFraming.takeLines(from: &buffer).first,
                    let request = try? JSONDecoder().decode(Request.self, from: line)
                else { return }
                let response: Response
                if request.token != Self.token {
                    response = .rejected("wrong session token")
                } else if case .step(let step, _) = request.body {
                    recorder.add(step)
                    response = .result(answer(step))
                } else {
                    response = .pong(RunnerInfo(deviceName: "fake", systemVersion: "0"))
                }
                connection.send(content: try? LineFraming.encode(response), completion: .idempotent)
            }
        }
        listener.start(queue: .global())
        ready.wait()
        port = listener.port!.rawValue
    }

    deinit { listener.cancel() }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [Step] = []

    var steps: [Step] { lock.withLock { received } }
    func add(_ step: Step) { lock.withLock { received.append(step) } }
}
