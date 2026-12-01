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
