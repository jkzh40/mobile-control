import Foundation
import MobileControlKit
import Network
import XCTest

@testable import MobileControlCore

final class SessionTests: XCTestCase {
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
        let (patched, count) = TestRunFile.patch(source, environment: ["PORT": "5"], recordsVideo: true)

        XCTAssertEqual(count, 1)
        let targets = try XCTUnwrap(
            ((patched as? [String: Any])?["TestConfigurations"] as? [[String: Any]])?.first?["TestTargets"]
                as? [[String: Any]])
        XCTAssertEqual(targets[0]["EnvironmentVariables"] as? [String: String], ["KEPT": "1", "PORT": "5"])
        XCTAssertEqual(targets[0]["PreferredScreenCaptureFormat"] as? String, "screenRecording")
        XCTAssertNil(targets[1]["EnvironmentVariables"])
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
            case .home:
                StepResult(id: step.id ?? "", action: "home", status: .failed, seconds: 0, error: "no", output: nil)
            default:
                StepResult(id: step.id ?? "", action: step.command.action, status: .ok, seconds: 0, output: nil)
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "mobile-control-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let artifacts = root.appending(path: "run")
        let session = runner.session(directory: root)

        let results = try StepRunner(session: session, store: SessionStore(directory: root), artifacts: artifacts).run([
            Step(id: "first", .screenshot), Step(id: "second", .screenshot), Step(id: "fails", .home),
            Step(id: "never", .screenshot),
        ])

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

/// Answers requests on a localhost port as the runner does, with a step
/// handler in place of XCUITest.
private final class FakeRunner: @unchecked Sendable {
    static let token = "secret"
    private let listener: NWListener
    private let recorder = Recorder()
    let port: UInt16

    /// A session on a simulator whose runner is this one, and whose
    /// xcodebuild is the test process, which runs.
    func session(directory: URL) -> SessionRecord {
        SessionRecord(
            device: DiscoveredDevice(
                name: "fake", identifier: "FAKE", kind: .simulator, available: true, operatingSystemVersion: "0"),
            host: "127.0.0.1", port: port, token: Self.token, pid: getpid(), directory: directory,
            recordsVideo: false, started: Date())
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
                } else if case .step(let step) = request.body {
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
