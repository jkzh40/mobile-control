import ArgumentParser
import Foundation
import MobileControlCore

struct SessionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session",
        abstract: "Keep a runner session open, so each command starts at once.",
        discussion: """
            Commands run in the device's session when it has one. Without one, a command starts a \
            session, which the commands after it reuse, and which ends after 60 s without a request.
            """,
        subcommands: [Start.self, Stop.self, Status.self])

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start a session on the device.")

        @OptionGroup var destination: DestinationOptions
        @OptionGroup var session: SessionFlags

        @Flag(help: "Record a device's log until the session stops, which writes each app's lines.")
        var deviceLog = false

        @Flag(
            help: """
                Record the Mac's microphone until the session stops, into narration.m4a. Each spoken sentence \
                becomes a note in the journal, and "mark start NAME" or "mark stop NAME" a mark.
                """)
        var narrate = false

        func run() throws {
            let automation = try destination.automation(followsSessions: false)
            var options = session.options()
            options.recordsDeviceLog = deviceLog
            options.narrator = narrate ? try NarrateWorkerCommand.arguments(device: automation.device.identifier) : nil
            let record = try StopSignals.during {
                try automation.launcher.start(on: automation.device, options: options)
            }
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
