import ArgumentParser
import Foundation
import MobileControlKit

// Commands that act on the system, whichever app is in front. They take no
// app, and report no changes: the tree they would compare is an app's.

struct HomeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "home", abstract: "Press the Home button.")

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(.button(.home))]) }
}

struct ButtonCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "button", abstract: "Press a hardware button.",
        discussion: "Volume buttons exist on devices only. A device without the button fails the step.")

    @Argument(help: "home, volumeUp, volumeDown, action or camera.")
    var button: DeviceButton

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(.button(button))]) }
}

struct OpenURLCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "open-url", abstract: "Open a URL as the system does: a web page in Safari, a link in its app.")

    @Argument(help: "The URL, with its scheme.")
    var url: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        guard let parsed = URL(string: url), parsed.scheme?.isEmpty == false else {
            throw ValidationError("\(url) is not a URL with a scheme")
        }
        try execution.run([Step(.openURL(parsed))])
    }
}

struct SiriCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "siri", abstract: "Ask Siri, as if the text were spoken.")

    @Argument(help: "What to ask.")
    var text: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(.siri(text: text))]) }
}

struct AppearanceCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appearance", abstract: "Switch the system to light or dark mode.")

    @Argument(help: "light or dark.")
    var appearance: Appearance

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(.appearance(appearance))]) }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show", abstract: "Show a system surface by its gesture, over whichever app is in front.",
        discussion: """
            Read and act on it in com.apple.springboard, with --current-state: tree com.apple.springboard \
            --current-state. Spotlight goes Home first.
            """)

    @Argument(help: "appSwitcher, notificationCenter, controlCenter or spotlight.")
    var surface: SystemSurface

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(.show(surface))]) }
}
