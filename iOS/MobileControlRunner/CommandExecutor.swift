import Foundation
import MobileControlKit
import XCTest

/// Performs steps on the app the last launch, activate or target named.
@MainActor
final class CommandExecutor {
    private let issues: IssueLog
    private var app: (bundleIdentifier: String, app: XCUIApplication)?
    private var touches: TouchSynthesizer?

    init(issues: IssueLog) { self.issues = issues }

    func run(_ step: Step) -> StepResult {
        let id = step.id ?? step.command.action
        let started = Date()
        issues.begin()
        do {
            let output = try perform(step.command)
            let seconds = Date().timeIntervalSince(started)
            let issues = issues.end()
            guard issues.isEmpty else {
                return StepResult(
                    id: id, action: step.command.action, status: .failed, seconds: seconds,
                    error: issues.joined(separator: "\n"), output: output)
            }
            return StepResult(id: id, action: step.command.action, status: .ok, seconds: seconds, output: output)
        } catch {
            let message = ([error.localizedDescription] + issues.end()).joined(separator: "\n")
            return StepResult(
                id: id, action: step.command.action, status: .failed, seconds: Date().timeIntervalSince(started),
                error: message, output: nil)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity - one case per command
    private func perform(_ command: Command) throws -> Output? {
        switch command {
        case .launch(let launch):
            let app = use(launch.bundleIdentifier)
            app.launchArguments = launch.arguments
            app.launchEnvironment = launch.environment
            app.launch()
            return .appState(Int(app.state.rawValue))
        case .activate(let bundleIdentifier):
            let app = use(bundleIdentifier)
            app.activate()
            return .appState(Int(app.state.rawValue))
        case .target(let bundleIdentifier):
            return .appState(Int(use(bundleIdentifier).state.rawValue))
        case .terminate:
            let app = try current()
            app.terminate()
            return .appState(Int(app.state.rawValue))
        case .idleWaits(let enabled):
            try MCEventSynthesis.setIdleWaitsEnabled(enabled)
            return nil
        case .wait(let query):
            let element = try ElementFinder(app: current()).existing(query)
            return .element(ElementFinder.snapshot(of: element))
        case .waitGone(let query):
            let element = ElementFinder(app: try current()).element(query.selector)
            guard element.waitForNonExistence(timeout: query.timeout) else {
                throw RunnerError("\(query.selector.description) still exists after \(query.timeout) s")
            }
            return .element(ElementFinder.snapshot(of: element))
        case .exists(let selector):
            return .element(ElementFinder.snapshot(of: ElementFinder(app: try current()).element(selector)))
        case .tap(let query):
            return try acting(on: query) { $0.tap() }
        case .doubleTap(let query):
            return try acting(on: query) { $0.doubleTap() }
        case .press(let query, let seconds):
            return try acting(on: query) { $0.press(forDuration: seconds) }
        case .type(let query?, let text):
            return try acting(on: query) {
                $0.tap()
                $0.typeText(text)
            }
        case .type(nil, let text):
            try current().typeText(text)
            return nil
        case .key(let key):
            try current().typeText(key.text)
            return nil
        case .swipe(let direction, let selector):
            let app = try current()
            let element = try selector.map { try ElementFinder(app: app).existing(ElementQuery($0)) } ?? app
            switch direction {
            case .up: element.swipeUp()
            case .down: element.swipeDown()
            case .left: element.swipeLeft()
            case .right: element.swipeRight()
            }
            return nil
        case .tapAt(let point, let space):
            try synthesizer().coordinate(point, space: space).tap()
            return nil
        case .elementAt(let point, let space):
            let app = try current()
            let target = try synthesizer().appPoint(point, space: space)
            let path = ElementFinder.node(of: try app.snapshot(), depth: 0, maxDepth: nil).path(to: target)
            return .elementsAt(path, hittable: ElementFinder(app: app).hittable(path.last))
        case .drag(let drag):
            try synthesizer().drag(drag)
            return nil
        case .gesture(let gesture):
            try synthesizer().play(gesture)
            return .gesture(fingers: gesture.touches.count, seconds: gesture.seconds)
        case .pause(let seconds):
            Thread.sleep(forTimeInterval: seconds)
            return nil
        case .home:
            XCUIDevice.shared.press(.home)
            return nil
        case .screenshot:
            return .artifact(Artifact(fileExtension: "png", data: XCUIScreen.main.screenshot().pngRepresentation))
        case .describe:
            return .artifact(Artifact(fileExtension: "txt", data: Data(try current().debugDescription.utf8)))
        case .tree(let maxDepth):
            return .tree(ElementFinder.node(of: try current().snapshot(), depth: 0, maxDepth: maxDepth))
        case .audit:
            try current().performAccessibilityAudit()
            return nil
        }
    }

    /// Makes bundleIdentifier the app later commands act on. Its screen
    /// mapping is found again, since a launch can change it.
    private func use(_ bundleIdentifier: String) -> XCUIApplication {
        touches = nil
        if let app, app.bundleIdentifier == bundleIdentifier { return app.app }
        let created = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app = (bundleIdentifier, created)
        return created
    }

    private func current() throws -> XCUIApplication {
        guard let app else { throw RunnerError("no app yet: start with launch, activate or target") }
        return app.app
    }

    private func synthesizer() throws -> TouchSynthesizer {
        if let touches { return touches }
        let touches = TouchSynthesizer(app: try current())
        self.touches = touches
        return touches
    }

    private func acting(on query: ElementQuery, _ action: (XCUIElement) -> Void) throws -> Output {
        let element = try ElementFinder(app: current()).existing(query)
        action(element)
        return .element(ElementFinder.snapshot(of: element))
    }
}

/// XCTest issues reported while a step runs: an action that failed. XCTest
/// reports them through record(_:), which is not main-actor isolated.
final class IssueLog: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String]?

    func begin() { lock.withLock { messages = [] } }

    /// Stops collecting and returns what was collected.
    func end() -> [String] {
        lock.withLock {
            defer { messages = nil }
            return messages ?? []
        }
    }

    /// Keeps message for the running step. False when no step runs.
    func take(_ message: String) -> Bool {
        lock.withLock {
            guard messages != nil else { return false }
            messages?.append(message)
            return true
        }
    }
}

extension KeyName {
    /// The text that types the key on the software keyboard.
    var text: String {
        switch self {
        case .return: "\n"
        case .delete: XCUIKeyboardKey.delete.rawValue
        case .tab: "\t"
        case .space: " "
        }
    }
}
