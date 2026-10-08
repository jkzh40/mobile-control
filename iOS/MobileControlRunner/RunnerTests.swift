import Foundation
import MobileControlKit
import UIKit
import XCTest

/// The session: one test that serves the CLI's requests until it asks to
/// stop, or until no request arrives for the idle timeout. A CLI that dies
/// without stopping would otherwise hold the device's test session forever.
@MainActor
final class RunnerTests: XCTestCase {
    private nonisolated let issues = IssueLog()
    private lazy var executor = CommandExecutor(issues: issues)

    override func setUp() {
        // A failing XCUITest action reports an issue to record(_:) and the
        // session goes on. The step that caused it fails.
        continueAfterFailure = true
    }

    override nonisolated func record(_ issue: XCTIssue) {
        if !issues.take(issue.compactDescription) { super.record(issue) }
    }

    func testServe() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment[RunnerEnvironment.port].flatMap(UInt16.init),
            let token = environment[RunnerEnvironment.token]
        else {
            throw RunnerError("the .xctestrun file lacks \(RunnerEnvironment.port) or \(RunnerEnvironment.token)")
        }
        let idleTimeout = environment[RunnerEnvironment.idleTimeout].flatMap(TimeInterval.init) ?? 1800
        let server = try CommandServer(port: port)
        try server.start()
        defer { server.stop() }
        let info = RunnerInfo(deviceName: UIDevice.current.name, systemVersion: UIDevice.current.systemVersion)

        var lastRequest = Date()
        while true {
            guard let incoming = server.next(timeout: 1) else {
                if Date().timeIntervalSince(lastRequest) > idleTimeout { return }
                continue
            }
            lastRequest = Date()
            let response: Response
            var stopping = false
            if let request = try? JSONDecoder().decode(Request.self, from: incoming.line) {
                if request.token != token {
                    response = .rejected("wrong session token")
                } else {
                    switch request.body {
                    case .ping: response = .pong(info)
                    case .step(let step): response = .result(executor.run(step))
                    case .stop:
                        response = .stopping
                        stopping = true
                    }
                }
            } else {
                response = .rejected("cannot read the request")
            }
            incoming.reply(try LineFraming.encode(response))
            if stopping { return }
        }
    }
}
