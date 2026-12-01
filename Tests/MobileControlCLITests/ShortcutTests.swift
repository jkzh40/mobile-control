import ArgumentParser
import MobileControlKit
import XCTest

@testable import MobileControlCLI

final class ShortcutTests: XCTestCase {
    /// The shortcut that runs each action that has one.
    private let shortcuts: [String: String] = [
        "wait": "wait", "waitGone": "wait", "exists": "exists", "tap": "tap", "press": "press", "type": "type",
        "key": "key", "swipe": "swipe", "tapAt": "tap-at", "elementAt": "element-at", "drag": "drag",
        "waitStable": "wait-stable", "orientation": "orientation", "location": "location",
        "locationRoute": "location", "clearLocation": "location", "button": "button", "openURL": "open-url",
        "siri": "siri", "appearance": "appearance", "show": "show", "screenshot": "screenshot",
        "describe": "describe", "tree": "tree", "audit": "audit", "see": "see", "find": "find",
        "compare": "compare", "waitScreen": "wait-screen",
    ]

    /// Fails when an action is added without a shortcut or a place in
    /// StepsCommand's list, which its help prints.
    func testEveryActionHasAShortcutOrRunsOnlyAsAStep() {
        let names = Set(MobileControl.configuration.subcommands.compactMap { $0.configuration.commandName })
        XCTAssertEqual(Set(shortcuts.keys).intersection(StepsCommand.actionsWithoutShortcut), [])
        XCTAssertEqual(Set(shortcuts.keys).union(StepsCommand.actionsWithoutShortcut), Command.actions)
        XCTAssertEqual(Set(shortcuts.values).subtracting(names), [])
    }
}
