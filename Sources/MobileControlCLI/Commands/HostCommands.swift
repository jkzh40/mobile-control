import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

struct LocationCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "location", abstract: "Simulate the device's location, on a device or a simulator.",
        discussion: "devicectl does it from the Mac, with or without a session. A route goes on moving.",
        subcommands: [Set.self, Route.self, Clear.self])

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Put the device at a coordinate.")

        @Option(parsing: .unconditional, help: "Latitude in decimal degrees.") var latitude: Double
        @Option(parsing: .unconditional, help: "Longitude in decimal degrees, negative west of Greenwich.")
        var longitude: Double
        @OptionGroup var execution: ExecutionOptions

        func run() throws {
            try execution.run([
                Step(id: "location", .location(try Coordinate(latitude: latitude, longitude: longitude)))
            ])
        }
    }

    struct Route: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Move the device along waypoints.")

        @Option(
            name: .customLong("waypoint"), parsing: .unconditionalSingleValue,
            help: "latitude,longitude. Repeat for each waypoint, at least two.")
        var waypoints: [String]
        @Option(help: "Meters per second.") var speed: Double
        @Option(help: "Seconds between location updates.") var interval: Double?
        @Option(help: "Meters between location updates. Excludes --interval.") var distance: Double?
        @OptionGroup var execution: ExecutionOptions

        func validate() throws {
            if interval != nil, distance != nil {
                throw ValidationError("--interval and --distance exclude each other")
            }
        }

        func run() throws {
            let coordinates = try waypoints.map { text -> Coordinate in
                let parts = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard parts.count == 2 else { throw ValidationError("waypoint \(text) is not latitude,longitude") }
                return try Coordinate(latitude: parts[0], longitude: parts[1])
            }
            let updates: LocationRoute.Updates = distance.map { .distance($0) } ?? .interval(interval ?? 1)
            let route = try LocationRoute(waypoints: coordinates, speed: speed, updates: updates)
            try execution.run([Step(id: "route", .locationRoute(route))])
        }
    }

    struct Clear: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Return the device to its real location.")

        @OptionGroup var execution: ExecutionOptions

        func run() throws { try execution.run([Step(id: "clear-location", .clearLocation)]) }
    }
}

struct RecordCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record", abstract: "Record the screen on demand, apart from any session.",
        discussion: """
            A simulator records with simctl. A device records with devicectl when it has the capability; \\
            otherwise start its session with --video to record through Xcode.
            """,
        subcommands: [Start.self, Stop.self])

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start recording.")

        @OptionGroup var destination: DestinationOptions

        @Option(help: "The .mp4 to write. Defaults to one in the session directory, or the artifacts directory.")
        var output: String?

        func run() throws {
            let automation = try destination.automation()
            let directory = try automation.session()?.newRunDirectory() ?? Automation.newArtifactsDirectory()
            let file = output.map(absolute) ?? directory.appending(path: "recording.mp4")
            try printJSON(try automation.startRecording(into: file))
        }
    }

    struct Stop: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop recording and print the file.")

        @OptionGroup var destination: DestinationOptions

        func run() throws {
            let automation = try destination.automation()
            guard let recording = try ScreenRecorder().recording(for: automation.device.identifier) else {
                throw MobileControlError.message("\(automation.device.name) is not recording")
            }
            print(try automation.stopRecording(recording).path)
        }
    }
}

struct ClipCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clip", abstract: "Cut part of a recording, without re-encoding it.")

    @Argument(help: "The recording.") var video: String
    @Argument(help: "Seconds from the recording's start.") var from: Double
    @Argument(help: "Seconds from the recording's start.") var to: Double

    @Option(help: "The .mp4 to write. Defaults to the recording's name with the times, next to it.")
    var output: String?

    func run() throws {
        let source = absolute(video)
        let name = "\(source.deletingPathExtension().lastPathComponent)-\(Self.text(from))-\(Self.text(to)).mp4"
        let file = output.map(absolute) ?? source.deletingLastPathComponent().appending(path: name)
        try VideoClip.cut(source, from: from, to: to, into: file)
        print(file.path)
    }

    private static func text(_ seconds: Double) -> String { String(format: "%.1fs", seconds) }
}

struct JournalCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "journal", abstract: "Summarize a session's journal, or export it as a plan.",
        discussion: "Reads the running session's journal, or the one --file names.")

    @OptionGroup var destination: DestinationOptions

    @Option(help: "A journal.jsonl file, of a session that has ended.")
    var file: String?

    @Option(help: "Write the steps that succeeded as a plan to this file.")
    var exportPlan: String?

    @Option(help: "The most recent steps to list.")
    var lastSteps = 30

    func run() throws {
        let journal: SessionJournal
        if let file {
            journal = SessionJournal(file: absolute(file))
        } else {
            let automation = try destination.automation()
            guard let session = try automation.session() else {
                throw MobileControlError.message("\(automation.device.name) has no session; pass --file")
            }
            journal = session.journal
        }
        let entries = try journal.entries()
        guard let exportPlan else { return print(JournalExport.summary(entries, lastSteps: lastSteps)) }
        let (plan, skipped) = JournalExport.plan(entries)
        guard let plan else { throw MobileControlError.message("the journal has no step that succeeded") }
        try JSONEncoder.prettyPrinted.encode(plan).write(to: absolute(exportPlan))
        print("wrote \(absolute(exportPlan).path): \(plan.commands.count) steps")
        for step in skipped { print("skipped \(step)") }
    }
}
