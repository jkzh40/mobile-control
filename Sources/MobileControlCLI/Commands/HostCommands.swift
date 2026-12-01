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
        commandName: "record", abstract: "Record the screen on demand, from the session's frames.",
        discussion: """
            A worker process records until record stop. A device without a session gets one, which goes on \
            after the recording.
            """,
        subcommands: [Start.self, Stop.self])

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start recording.")

        @OptionGroup var destination: DestinationOptions
        @OptionGroup var session: SessionFlags
        @OptionGroup var frames: FrameOptions

        @Option(help: "The .mp4 to write. Defaults to one in the session directory, or the artifacts directory.")
        var output: String?

        func run() throws {
            let automation = try destination.automation()
            let file = try output.map(absolute) ?? automation.defaultRecordingFile()
            let worker = try RecordWorkerCommand.arguments(
                device: automation.device.identifier, file: file, request: frames.request())
            try printJSON(try automation.startRecording(into: file, worker: worker, options: session.options()))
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

/// How a stream of frames is captured. Shared by every command that streams.
struct FrameOptions: ParsableArguments {
    @Option(help: "JPEG quality of each frame, above 0 to 1.")
    var quality = FrameRequest.defaultQuality

    @Option(help: "The most frames a second.")
    var fps = FrameRequest.defaultFramesPerSecond

    func request(count: Int? = nil) throws -> FrameRequest {
        do {
            return try FrameRequest(quality: quality, framesPerSecond: fps, count: count)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
    }

    func validate() throws { _ = try request() }
}

struct FramesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "frames", abstract: "Stream the screen's frames and report the stream, or write them as JPEGs.",
        discussion: """
            The runner captures the screen beside the session's steps. A frame identical to the one before is not \
            sent, so a still screen sends none.
            """)

    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags
    @OptionGroup var frames: FrameOptions

    @Option(help: "Seconds to stream.")
    var seconds = 5.0

    @Option(help: "Frames to stream before stopping, within --seconds.")
    var count: Int?

    @Option(help: "A directory to write each frame to, as NNNNNN.jpg.")
    var output: String?

    func validate() throws {
        guard seconds > 0 else { throw ValidationError("--seconds must be above 0") }
    }

    func run() throws {
        let request = try frames.request(count: count)
        let summary = try destination.automation().withSession(options: session.options()) { record in
            try FrameRun.collect(session: record, request: request, seconds: seconds, into: output.map(absolute))
        }
        try printJSON(summary)
        if summary.failure != nil { throw ExitCode.failure }
    }
}

/// The process that owns a recording from record start to record stop.
struct RecordWorkerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record-worker", abstract: "Record a session's frames until SIGINT.", shouldDisplay: false)

    @Option var device: String
    @Option var output: String
    @OptionGroup var frames: FrameOptions

    /// The command line of a worker for device.
    static func arguments(device: String, file: URL, request: FrameRequest) throws -> [String] {
        guard let executable = Bundle.main.executableURL?.path else {
            throw MobileControlError.message("cannot find the mobile-control executable")
        }
        return [
            executable, configuration.commandName ?? "record-worker", "--device", device, "--output", file.path,
            "--quality", String(request.quality), "--fps", String(request.framesPerSecond),
        ]
    }

    func run() throws {
        guard let session = try SessionStore().session(for: device) else {
            throw MobileControlError.message("\(device) has no session to record")
        }
        let recorder = try StreamRecorder(session: session, file: absolute(output), request: frames.request())
        print(ScreenRecorder.startedLine)
        fflush(stdout)
        let stopped = DispatchSemaphore(value: 0)
        var sources: [DispatchSourceSignal] = []
        for signal in [SIGINT, SIGTERM] {
            Darwin.signal(signal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .global())
            source.setEventHandler { stopped.signal() }
            source.resume()
            sources.append(source)
        }
        // The stream also ends when the session stops.
        while stopped.wait(timeout: .now() + 1) == .timedOut, !recorder.streamEnded {}
        try printJSON(try recorder.stop())
        for source in sources { source.cancel() }
    }
}
