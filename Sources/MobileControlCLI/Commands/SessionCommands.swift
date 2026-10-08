import ArgumentParser
import Foundation
import MobileControlCore

struct SessionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session",
        abstract: "Keep a runner session open, so each command starts at once.",
        discussion: """
            Commands run in the device's session when it has one. Without one, each command starts a \
            session and stops it after, which takes seconds on a device.
            """,
        subcommands: [Start.self, Stop.self, Status.self])

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start a session on the device.")

        @OptionGroup var destination: DestinationOptions
        @OptionGroup var session: SessionFlags

        func run() throws {
            let automation = try destination.automation()
            let record = try automation.launcher.start(on: automation.device, options: session.options)
            try printJSON(record)
        }
    }

    struct Stop: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop the device's session.")

        @OptionGroup var destination: DestinationOptions

        @Option(help: "Where a recorded session's video goes. Defaults to a new artifacts directory.")
        var output: String?

        func run() throws {
            let automation = try destination.automation()
            guard let record = try automation.launcher.store.session(for: automation.device.identifier) else {
                throw MobileControlError.message("\(automation.device.name) has no session")
            }
            let videos = try automation.launcher.stop(
                record, videosInto: output.map(absolute) ?? Automation.newArtifactsDirectory())
            for video in videos { print(video.path) }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the running sessions.")

        func run() throws { try printJSON(try SessionStore().all()) }
    }
}
