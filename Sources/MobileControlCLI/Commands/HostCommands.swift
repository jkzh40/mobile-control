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

        @Flag(
            help: """
                Record the Mac's microphone until record stop, into <recording>-narration.m4a. Each spoken \
                sentence becomes a note in the journal, and "mark start NAME" or "mark stop NAME" a mark.
                """)
        var narrate = false

        func run() throws {
            let automation = try destination.automation()
            let file = try output.map(absolute) ?? automation.defaultRecordingFile()
            let worker = try RecordWorkerCommand.arguments(
                device: automation.device.identifier, file: file, request: frames.request())
            let narrator = narrate ? try NarrateWorkerCommand.arguments(device: automation.device.identifier) : nil
            try printJSON(
                try automation.startRecording(
                    into: file, worker: worker, narrator: narrator, options: session.options()))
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
        let file = output.map(absolute) ?? VideoClip.defaultFile(for: source, from: from, to: to)
        try VideoClip.cut(source, from: from, to: to, into: file)
        print(file.path)
    }
}

struct JournalCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "journal", abstract: "Summarize a session's journal, follow it, or export it as a plan.",
        discussion: """
            Reads the running session's journal, or the one --file names. Each entry's sequence number is its \
            line in journal.jsonl. --run, --last-run and --mark choose the steps --export-plan writes.
            """,
        subcommands: [Mark.self, Note.self])

    @OptionGroup var destination: DestinationOptions

    @Option(help: "A journal.jsonl file, of a session that has ended.")
    var file: String?

    @Option(help: "Write the steps whose action ran as a plan to this file.")
    var exportPlan: String?

    @Option(name: .customLong("run"), help: "Export the steps of this run.")
    var runId: String?

    @Flag(help: "Export the steps of the last run.")
    var lastRun = false

    @Option(help: "Export the steps inside the last mark of this name.")
    var mark: String?

    @Flag(help: "Keep read-only steps in the plan: tree, screenshot, describe, exists, elementAt and see.")
    var keepReads = false

    @Option(help: "Summarize, or follow, only the entries after this sequence number.")
    var since: Int?

    @Flag(help: "Print each new entry as a JSON line until the session stops.")
    var follow = false

    @Option(help: "The most recent steps to list.")
    var lastSteps = JournalExport.defaultLastSteps

    func validate() throws {
        if exportPlan == nil, runId != nil || lastRun || mark != nil || keepReads {
            throw ValidationError("--run, --last-run, --mark and --keep-reads go with --export-plan")
        }
        if follow, exportPlan != nil { throw ValidationError("--follow does not export a plan") }
        if let since, since < 0 { throw ValidationError("--since is a sequence number, 0 or more") }
    }

    func run() throws {
        let journal = try JournalCommand.journal(file: file, destination: destination)
        if follow { return try JournalCommand.follow(journal, since: since) }
        let entries = try journal.entries()
        guard let exportPlan else {
            return print(JournalExport.summary(entries, since: since ?? 0, lastSteps: lastSteps))
        }
        let range = try JournalRange(run: runId, lastRun: lastRun, mark: mark)
        for line in try JournalExport.writePlan(entries, range: range, keepsReads: keepReads, to: absolute(exportPlan))
        {
            print(line)
        }
    }

    static func journal(file: String?, destination: DestinationOptions) throws -> SessionJournal {
        if let file { return SessionJournal(file: absolute(file)) }
        let automation = try destination.automation()
        guard let session = try automation.session() else {
            throw MobileControlError.message("\(automation.device.name) has no session; pass --file")
        }
        return session.journal
    }

    /// How often --follow reads the journal again.
    private static let followInterval = 0.5

    /// Prints the entries after since, or from now, as they arrive, until
    /// the session stops. Entries a narration inserts among the printed
    /// ones print too, with their sequence numbers.
    private static func follow(_ journal: SessionJournal, since: Int?) throws {
        let entries = try journal.entries()
        var known = Array(entries.prefix(since ?? entries.count))
        while true {
            let entries = try journal.entries()
            for index in JournalEntry.unseen(in: entries, known: known) {
                print(try SessionJournal.line(NumberedEntry(seq: index + 1, entry: entries[index])))
                if entries[index].event == .sessionStopped { return }
            }
            known = entries
            fflush(stdout)
            Thread.sleep(forTimeInterval: followInterval)
        }
    }

    struct Mark: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start or stop a named range of the running session's journal.",
            discussion: "Marks nest, and do not overlap partly. journal --export-plan --mark exports one.")

        @OptionGroup var destination: DestinationOptions

        @Argument(help: "start or stop.") var edge: JournalMark.Edge
        @Argument(help: "The mark's name.") var name: String

        func run() throws {
            let seq = try JournalCommand.journal(file: nil, destination: destination).mark(edge, name)
            print("#\(seq) mark \(edge.rawValue) \(name)")
        }
    }
}

struct ReportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "report", abstract: "Write a bug report of a failed step or a crash, to paste into an issue.",
        discussion: """
            Writes report-<seq> in the session directory: repro.json, the plan that replays the steps from the \
            app's last launch to the failure, clip.mp4, the seconds before the failure from the recording that \
            ran then, the screen and tree after it, the crash report, log-errors.txt and report.md. Reports the \
            journal's last failed step or crash, or the one --run, --last-run or --seq names.
            """)

    @OptionGroup var destination: DestinationOptions

    @Option(help: "A journal.jsonl file, of a session that has ended.")
    var file: String?

    @Option(name: .customLong("run"), help: "Report the first failure of this run.")
    var runId: String?

    @Flag(help: "Report the first failure of the last run.")
    var lastRun = false

    @Option(help: "Report the failed step at this sequence number.")
    var seq: Int?

    @Option(help: "Seconds before the failure that the clip, the log errors and the notes cover.")
    var seconds = BugReport.defaultSeconds

    @Option(help: "An empty or new directory to write. Defaults to report-<seq> in the journal's directory.")
    var output: String?

    func run() throws {
        let failure = try ReportedFailure(run: runId, lastRun: lastRun, seq: seq)
        let journal = try JournalCommand.journal(file: file, destination: destination)
        let session = file == nil ? try destination.automation().session() : nil
        let written = try BugReport.write(
            journal, failure: failure, seconds: seconds, into: output.map(absolute), session: session)
        for line in written.lines { print(line) }
    }
}

extension JournalMark.Edge: ExpressibleByArgument {}

extension JournalCommand {
    struct Note: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add a note to the running session's journal, at the current time.",
            discussion: "The summary lists notes. A note is not a step, so --export-plan leaves it out.")

        @OptionGroup var destination: DestinationOptions
        @Argument(help: "The note's text.") var text: String

        func run() throws {
            let seq = try JournalCommand.journal(file: nil, destination: destination).note(text)
            print("#\(seq) note")
        }
    }
}

/// The process that owns a narration, from its start to its session's or
/// its recording's stop.
struct NarrateWorkerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "narrate-worker",
        abstract: "Record the Mac's microphone until SIGINT, then put what it heard in the session's journal.",
        shouldDisplay: false)

    @Option var device: String
    @Argument var output: String

    /// The worker's command, without the audio file, which the narration's start adds.
    static func arguments(device: String) throws -> [String] {
        guard let executable = Bundle.main.executableURL?.path else {
            throw MobileControlError.message("cannot find the mobile-control executable")
        }
        return [executable, configuration.commandName ?? "narrate-worker", "--device", device]
    }

    func run() throws {
        guard let session = try SessionStore().session(for: device) else {
            throw MobileControlError.message("\(device) has no session to narrate")
        }
        let stopped = DispatchSemaphore(value: 0)
        var sources: [DispatchSourceSignal] = []
        for signal in [SIGINT, SIGTERM] {
            Darwin.signal(signal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .global())
            source.setEventHandler { stopped.signal() }
            source.resume()
            sources.append(source)
        }
        try Narrator.record(into: absolute(output), session: session, stopped: stopped)
        for source in sources { source.cancel() }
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
        let summary = try destination.automation().withSession(options: session.lingeringOptions()) { record in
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
        print(ScreenRecorder.startedLine(at: recorder.started))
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
