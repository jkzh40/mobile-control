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
        try MCEventSynthesis.installIdleWaits()
        let screen = try ScreenCapture.measure()
        let executor = CommandExecutor(issues: issues, screen: screen)
        let streamer = FrameStreamer(screen: screen)
        let server = try CommandServer(port: port, token: token, streamer: streamer)
        try server.start()
        defer {
            server.stop()
            streamer.stopAll()
        }
        let info = RunnerInfo(deviceName: UIDevice.current.name, systemVersion: UIDevice.current.systemVersion)

        var lastRequest = Date()
        while true {
            guard let incoming = server.next(timeout: 1) else {
                if streamer.isStreaming { lastRequest = Date() }
                if Date().timeIntervalSince(lastRequest) > idleTimeout { return }
                continue
            }
            lastRequest = Date()
            // A client that timed out has closed its connection. Running its
            // request would hold up the requests behind it, stop included.
            if incoming.clientClosed() { continue }
            switch incoming.body {
            case .ping: incoming.reply(.pong(info))
            case .step(let step, let redactsText):
                incoming.reply(.result(executor.run(step, redactsText: redactsText)))
            case .frames: incoming.reply(.rejected("the server streams frames itself"))
            case .stop:
                incoming.reply(.stopping)
                return
            }
        }
    }
}
