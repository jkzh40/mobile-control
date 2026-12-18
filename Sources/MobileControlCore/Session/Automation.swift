import Foundation
import MobileControlKit

/// Runs steps on a device: in its running session when it has one, or in a
/// session started for the run, which later commands reuse until it ends
/// after its idle timeout.
public struct Automation: Sendable {
    public let launcher: SessionLauncher
    public let device: DiscoveredDevice

    public init(launcher: SessionLauncher, device: DiscoveredDevice) {
        self.launcher = launcher
        self.device = device
    }

    /// The device and team given, and the checkout at projectRoot, or else
    /// the one ProjectLayout finds. Without a device, a running session
    /// chooses it, as sessionDevice says, unless followsSessions is false.
    /// Then the configured device does, and a note names the choice. A UDID
    /// with a running session takes the device from the session's record,
    /// which saves listing the devices.
    public static func configured(
        projectRoot: String?, device: String?, team: String?, followsSessions: Bool = true
    ) throws -> Automation {
        let config = try MobileControlConfigStore().load()
        let launcher = SessionLauncher(
            layout: try ProjectLayout.discover(explicit: projectRoot), team: team ?? config.team)
        if let device {
            let target =
                try launcher.store.session(for: device)?.device ?? DeviceDiscovery.destination(device, config: config)
            return Automation(launcher: launcher, device: target)
        }
        if followsSessions,
            let running = try sessionDevice(configured: config.device, sessions: launcher.store.all().map(\.device))
        {
            note("using \(running.name): its session runs")
            return Automation(launcher: launcher, device: running)
        }
        let target =
            try config.device.flatMap { try launcher.store.session(for: $0)?.device }
            ?? DeviceDiscovery.destination(nil, config: config)
        note("using \(target.name): the configured device")
        return Automation(launcher: launcher, device: target)
    }

    /// The device of the one running session. Among several, the configured
    /// device's, and an error when it has none. Nil when no session runs.
    static func sessionDevice(configured: String?, sessions: [DiscoveredDevice]) throws -> DiscoveredDevice? {
        guard sessions.count > 1 else { return sessions.first }
        if let configured, let match = sessions.first(where: { $0.identifier == configured || $0.name == configured }) {
            return match
        }
        let list = sessions.map { "  \($0.name)  \($0.identifier)" }.joined(separator: "\n")
        throw MobileControlError.message("sessions run on several devices; pass --device:\n" + list)
    }

    public func installedApps(matching query: String?) throws -> [InstalledApp] {
        InstalledApps.matching(query, in: try InstalledApps.list(on: device.identifier))
    }

    public func session() throws -> SessionRecord? { try launcher.store.session(for: device.identifier) }

    /// The app's newest crash report in the session that no step reported,
    /// copied into directory. Nil without a session, or when none arrives
    /// within CrashReports.reportTimeout. A step reports the crash of an app
    /// it saw running. This finds the crash of an app that a URL started
    /// and that ended before the step did.
    public func unreportedCrash(of bundleIdentifier: String, into directory: URL) throws -> CrashSummary? {
        guard var record = try session(),
            let crash = try CrashReports.find(bundleIdentifier, session: record, into: directory)
        else { return nil }
        record.reportedCrashes.append(crash.name)
        try launcher.store.save(record)
        return crash.summary
    }

    /// Runs body in the device's session, or in one started with options,
    /// which goes on after body.
    public func withSession<T>(options: SessionOptions, _ body: (SessionRecord) throws -> T) throws -> T {
        if let running = try session() {
            // A lingering runner that ended when idle stops listening a
            // moment before its xcodebuild ends and its record goes.
            guard running.lingers == true, try !RunnerConnection.isListening(host: running.host, port: running.port)
            else { return try body(running) }
            note("the session on \(device.name) ended after its idle timeout; starting another")
            try launcher.stop(running)
        }
        let started = try launcher.start(on: device, options: options)
        if options.lingers {
            note(
                "the session serves later commands, and ends after \(Int(options.idleTimeout)) s without one, "
                    + "or at session stop")
        }
        return try body(started)
    }

    /// Plays steps and reports them. artifacts defaults to a new directory in
    /// the session's. video records the run from the session's frames. A
    /// run with a trace template records an Instruments trace into its
    /// directory, and returns once xctrace has saved it.
    public func run(_ planned: PlanRun, options: SessionOptions, video: FrameRequest? = nil, artifacts: URL? = nil)
        throws -> Report
    {
        if video != nil { try planned.checkRecordable() }
        let running = try session()
        if running == nil, video == nil, !planned.capturesEachStep, planned.traceTemplate == nil,
            !planned.steps.contains(where: \.command.needsSession)
        {
            let directory = artifacts ?? Self.newArtifactsDirectory()
            let names = StepRunner.fileNames(planned.steps + planned.finally)
            let played = try planned.play(
                attempt: { StepRunner.onDevice(try planned.playing($1), on: device) },
                finish: { index, _, result in
                    try StepRunner.writingFile(of: result, as: names[index], into: directory) {
                        try StepRunner.hidingSecrets($0, of: planned) {
                            throw MobileControlError.message("no session reads the tree")
                        }
                    }
                })
            return Report(
                device: device.identifier, artifacts: directory, results: played.results, finally: played.finally,
                videos: [])
        }
        return try withSession(options: options) { session in
            let directory = artifacts ?? session.newRunDirectory()
            var planned = planned
            let trace = try planned.traceTemplate.map {
                try PlanTrace.start(template: $0, planned: &planned, session: session, into: directory)
            }
            var spans: [StepSpan] = []
            let played: (results: [StepResult], finally: [StepResult])
            let videos: [URL]
            do {
                (played, videos) = try recording(video, session, into: directory) {
                    try StepRunner(
                        session: session, store: launcher.store, artifacts: directory,
                        standIns: StandInLibraries(root: launcher.layout.root)
                    ).run(planned) {
                        spans.append($0)
                    }
                }
            } catch {
                trace?.abandon()
                throw error
            }
            var report = Report(
                device: device.identifier, artifacts: directory, results: played.results, finally: played.finally,
                videos: videos)
            report.trace = try trace?.stop(spans: spans).path
            return report
        }
    }

    /// Runs body, recording the screen around it when request is set.
    private func recording<T>(
        _ request: FrameRequest?, _ session: SessionRecord, into directory: URL, _ body: () throws -> T
    ) throws -> (T, [URL]) {
        guard let request else { return (try body(), []) }
        let file = directory.appending(path: "recording.mp4")
        let recorder = try StreamRecorder(session: session, file: file, request: request)
        try session.journal.append(.recording(.recordingStarted, file: file, time: recorder.started))
        let results: T
        do {
            results = try body()
        } catch {
            _ = try? recorder.stop()
            throw error
        }
        _ = try recorder.stop()
        try session.journal.append(.recording(.recordingStopped, file: file))
        return (results, [file])
    }

    /// Starts worker, which records the screen into file, in the device's
    /// session. A device without one gets one, which goes on after the
    /// recording. narrator, the narrate worker's command, records the Mac's
    /// microphone too, into a file next to file.
    public func startRecording(into file: URL, worker: [String], narrator: [String]? = nil, options: SessionOptions)
        throws -> Recording
    {
        let session = try session() ?? launcher.start(on: device, options: options)
        if narrator != nil, let narration = session.narration {
            throw MobileControlError.message(
                "the session already narrates into \(narration.file.path); record without --narrate")
        }
        let narration = try narrator.map {
            try Narrator.start(
                $0,
                into: file.deletingLastPathComponent().appending(
                    path: "\(file.deletingPathExtension().lastPathComponent)-narration.m4a"))
        }
        let recording: Recording
        do {
            recording = try ScreenRecorder().start(device, into: file, worker: worker, narration: narration)
        } catch {
            if let narration { Narrator.requestStop(narration) }
            throw error
        }
        try session.journal.append(.recording(.recordingStarted, file: file, time: recording.started))
        return recording
    }

    /// Stops the recording and its narration. The narration's notes go into
    /// the journal before the recording's stop.
    public func stopRecording(_ recording: Recording) throws -> URL {
        if let narration = recording.narration { Narrator.requestStop(narration) }
        let file = try ScreenRecorder().stop(recording)
        let stopped = Date()
        if let narration = recording.narration { Narrator.wait(for: narration) }
        try session()?.journal.append(.recording(.recordingStopped, file: file, time: stopped))
        return file
    }

    /// Where a recording goes by default: the session's new run directory,
    /// or a new artifacts directory.
    public func defaultRecordingFile() throws -> URL {
        (try session()?.newRunDirectory() ?? Self.newArtifactsDirectory()).appending(path: "recording.mp4")
    }

    public static func newArtifactsDirectory() -> URL {
        XDGDirectories.artifacts.appending(path: Timestamp.directoryName(Date()))
    }
}
