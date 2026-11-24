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

        @Flag(help: "Record the screen through Xcode until the session stops. A simulator can use record instead.")
        var video = false

        @Flag(help: "Record a device's log until the session stops, which writes each app's lines.")
        var deviceLog = false

        func run() throws {
            let automation = try destination.automation()
            var options = session.options(recordsVideo: video)
            options.recordsDeviceLog = deviceLog
            let record = try automation.launcher.start(on: automation.device, options: options)
            try printJSON(record)
        }
    }

    struct Stop: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop the device's session.")

        @OptionGroup var destination: DestinationOptions

        func run() throws {
            let automation = try destination.automation()
            guard let record = try automation.session() else {
                throw MobileControlError.message("\(automation.device.name) has no session")
            }
            try printJSON(try automation.launcher.stop(record))
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the running sessions.")

        func run() throws { try printJSON(try SessionStore().all()) }
    }
}
