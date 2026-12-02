import ArgumentParser
import Foundation
import MobileControlKit

// Commands that change which apps the device has. The Mac runs them with
// simctl or devicectl, with or without a session.

struct InstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install", abstract: "Install an app from a .app or .ipa on the Mac.")

    @Argument(help: "The .app or .ipa, built for the device or the Simulator.")
    var path: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "install", .install(path: absolute(path).path))]) }
}

struct UninstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "uninstall", abstract: "Remove an app and its data.")

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "uninstall", .uninstall(bundleIdentifier: bundleIdentifier))]) }
}

struct ResetAppCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reset-app", abstract: "Uninstall an app and install it again, which clears its data.",
        discussion: """
            Installs from --path, or on a simulator without it, from the installed bundle. A device needs --path: \
            devicectl cannot copy an installed app off the device.
            """)

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @Option(help: "The .app or .ipa to install again.")
    var path: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        try execution.run([
            Step(id: "reset-app", .resetApp(bundleIdentifier: bundleIdentifier, path: path.map { absolute($0).path }))
        ])
    }
}

// Simulator controls. simctl runs them from the Mac, with or without a
// session, and they fail on a device.

struct PushCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "push", abstract: "Deliver a push notification to an app, on a simulator.",
        discussion: #"The payload is a JSON object with an aps key, such as {"aps": {"alert": "Hello"}}."#)

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @Option(help: "The payload as JSON.")
    var payload: String?

    @Option(help: "A JSON file that holds the payload.")
    var file: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        let push: PushPayload
        switch (payload, file) {
        case (let payload?, nil):
            do {
                push = .payload(try JSONDecoder().decode([String: JSONValue].self, from: Data(payload.utf8)))
            } catch {
                throw ValidationError("--payload is not a JSON object: \(error)")
            }
        case (nil, let file?): push = .path(absolute(file).path)
        default: throw ValidationError("give --payload or --file")
        }
        try execution.run([Step(id: "push", .push(bundleIdentifier: bundleIdentifier, push))])
    }
}

extension StatusBarOverride.BatteryState: ExpressibleByArgument {}

struct StatusBarCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status-bar", abstract: "Override what a simulator's status bar shows, or clear the overrides.")

    @Option(help: "A time such as 9:41, or an ISO date, which sets the date too.")
    var time: String?

    @Option(help: "From 0 to 100.")
    var batteryLevel: Int?

    @Option(help: "charging, charged or discharging.")
    var batteryState: StatusBarOverride.BatteryState?

    @Option(help: "From 0 to 3.")
    var wifiBars: Int?

    @Option(help: "From 0 to 4.")
    var cellularBars: Int?

    @Option(help: "The carrier's name.")
    var operatorName: String?

    @Flag(help: "Clear the overrides. Excludes the other options.")
    var clear = false

    @OptionGroup var execution: ExecutionOptions

    private var override: StatusBarOverride {
        StatusBarOverride(
            time: time, batteryLevel: batteryLevel, batteryState: batteryState, wifiBars: wifiBars,
            cellularBars: cellularBars, operatorName: operatorName)
    }

    func validate() throws {
        if clear {
            guard override == StatusBarOverride() else { throw ValidationError("--clear excludes the other options") }
            return
        }
        do {
            try override.validate()
        } catch let error as CommandError {
            throw ValidationError(error.message)
        }
    }

    func run() throws { try execution.run([Step(id: "status-bar", .statusBar(clear ? nil : override))]) }
}

struct ClipboardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clipboard", abstract: "Set or read a simulator's clipboard.",
        discussion: "With text, sets the clipboard. Without, prints the report with the clipboard's text.")

    @Argument(help: "The text to put on the clipboard.")
    var text: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "clipboard", .clipboard(text))]) }
}

extension BiometricEvent: ExpressibleByArgument {}

struct BiometricCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "biometric", abstract: "Enroll a simulator in Face ID or Touch ID, or answer its prompt.",
        discussion: "match and fail answer the prompt in front, which shows once the app asks to authenticate.")

    @Argument(help: "enroll, unenroll, match or fail.")
    var event: BiometricEvent

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "biometric", .biometric(event))]) }
}
