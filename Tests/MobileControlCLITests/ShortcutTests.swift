import ArgumentParser
import MobileControlKit
import XCTest

@testable import MobileControlCLI

final class ShortcutTests: XCTestCase {
    private let shortcuts: [String: String] = [
        "wait": "wait", "waitGone": "wait", "exists": "exists", "tap": "tap", "press": "press", "type": "type",
        "key": "key", "hideKeyboard": "hide-keyboard", "accessibilityAction": "accessibility-action",
        "adjust": "adjust", "swipe": "swipe",
        "scrollTo": "scroll-to", "tapAt": "tap-at",
        "elementAt": "element-at",
        "drag": "drag",
        "waitStable": "wait-stable", "orientation": "orientation", "location": "location",
        "locationRoute": "location", "clearLocation": "location", "install": "install", "uninstall": "uninstall",
        "resetApp": "reset-app", "button": "button", "openURL": "open-url",
        "siri": "siri", "appearance": "appearance", "show": "show", "alert": "alert", "permission": "permission",
        "push": "push",
        "statusBar": "status-bar", "clipboard": "clipboard", "biometric": "biometric",
        "keychain": "keychain", "addMedia": "add-media", "contentSize": "content-size",
        "increaseContrast": "increase-contrast", "networkRecording": "network", "har": "network",
        "clock": "clock", "deviceState": "device-state",
        "screenshot": "screenshot",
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

    /// Fails when two of a command's options share a name, which
    /// ArgumentParser rejects on every run of that command.
    func testEveryCommandsOptionsParse() {
        var commands = MobileControl.configuration.subcommands
        while let command = commands.popLast() {
            commands += command.configuration.subcommands
            do {
                _ = try command.parseAsRoot(["--help"])
            } catch {
                XCTAssertEqual(command.exitCode(for: error), .success, "\(command): \(error)")
            }
        }
    }

    /// Fails if the screen options bypass the rule a plan's selector keeps:
    /// text or an image excludes the tree's fields.
    func testAScreenSelectorOptionExcludesTheElementOptions() throws {
        XCTAssertThrowsError(try SelectorOptions.parse(["--text", "General", "--type", "button"])) {
            XCTAssertEqual(
                SelectorOptions.message(for: $0),
                "--text or --image excludes --ref, --type, --id, --id-prefix, --label, --label-contains, "
                    + "--label-matches, --value, --value-contains, --value-matches and "
                    + "--within-type/--within-id/--within-label")
        }
        XCTAssertNotNil(try SelectorOptions.parse(["--text", "General"]).optionalQuery?.selector.screen)
    }

    /// Fails when a selector field has no flag, so a CLI error would name
    /// the plan's field, or when a flag in the table is not an option.
    func testEverySelectorFieldHasAFlag() {
        let help = SelectorOptions.helpMessage()
        for field in ElementSelector.CodingKeys.allCases {
            guard let flags = SelectorOptions.flags[field] else { return XCTFail("\(field.rawValue) has no flag") }
            for flag in flags.split(separator: "/") {
                XCTAssertTrue(help.contains(flag + " "), "\(flag) is not an option")
            }
        }
    }
}
