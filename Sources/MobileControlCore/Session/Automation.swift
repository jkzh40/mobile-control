import Foundation
import MobileControlKit

/// Runs steps on a device: in its running session when it has one, or in a
/// session started for the run and stopped after it.
public struct Automation: Sendable {
    public let launcher: SessionLauncher
    public let device: DiscoveredDevice

    public init(launcher: SessionLauncher, device: DiscoveredDevice) {
        self.launcher = launcher
        self.device = device
    }

    /// The device and team given, or else the configured ones, and the
    /// checkout at projectRoot, or else the one ProjectLayout finds. A UDID
    /// with a running session takes the device from the session's record,
    /// which saves listing the devices.
    public static func configured(projectRoot: String?, device: String?, team: String?) throws -> Automation {
        let config = try MobileControlConfigStore().load()
        let launcher = SessionLauncher(
            layout: try ProjectLayout.discover(explicit: projectRoot), team: team ?? config.team)
        let query = device ?? config.device
        let target =
            try query.flatMap { try launcher.store.session(for: $0)?.device }
            ?? DeviceDiscovery.destination(query, config: config)
        return Automation(launcher: launcher, device: target)
    }

    public func installedApps(matching query: String?) throws -> [InstalledApp] {
        InstalledApps.matching(query, in: try InstalledApps.list(on: device.identifier))
    }

    public func session() throws -> SessionRecord? { try launcher.store.session(for: device.identifier) }

    /// Plays steps and reports them. artifacts defaults to a new directory in
    /// the session's. recordsVideo records the run: on a simulator for this
    /// run alone, on a device through Xcode for the session, which a running
    /// session must have been started with.
    public func run(_ steps: [Step], options: SessionOptions, recordsVideo: Bool = false, artifacts: URL? = nil)
        throws -> Report
    {
        let recordsRun = recordsVideo && device.kind == .simulator
        let running = try session()
        if running == nil, !recordsVideo, steps.allSatisfy(\.command.runsOnHost) {
            let directory = artifacts ?? Self.newArtifactsDirectory()
            return Report(
                device: device.identifier, artifacts: directory,
                results: steps.map { StepRunner.host($0, on: device) }, videos: [])
        }
        if let running {
            if recordsVideo, device.kind == .physical, !running.recordsVideo {
                throw MobileControlError.message(
                    "\(device.name)'s session records no video; stop it or start one with --video")
            }
            let directory = artifacts ?? running.newRunDirectory()
            let (results, recording) = try recordingIf(recordsRun, running, into: directory) {
                try StepRunner(session: running, store: launcher.store, artifacts: directory).run(steps)
            }
            return Report(device: device.identifier, artifacts: directory, results: results, videos: recording)
        }
        var sessionOptions = options
        sessionOptions.recordsVideo = recordsVideo && device.kind == .physical
        let session = try launcher.start(on: device, options: sessionOptions)
        let directory = artifacts ?? session.newRunDirectory()
        let results: [StepResult]
        let recording: [URL]
        do {
            (results, recording) = try recordingIf(recordsRun, session, into: directory) {
                try StepRunner(session: session, store: launcher.store, artifacts: directory).run(steps)
            }
        } catch {
            _ = try? launcher.stop(session)
            throw error
        }
        let videos = try launcher.stop(session).videos.map { URL(fileURLWithPath: $0) }
        return Report(device: device.identifier, artifacts: directory, results: results, videos: recording + videos)
    }

    /// Runs body, recording the screen around it when records is set.
    private func recordingIf(
        _ records: Bool, _ session: SessionRecord, into directory: URL, _ body: () throws -> [StepResult]
    ) throws -> ([StepResult], [URL]) {
        guard records else { return (try body(), []) }
        let recording = try startRecording(into: directory.appending(path: "recording.mp4"))
        let results: [StepResult]
        do {
            results = try body()
        } catch {
            _ = try? stopRecording(recording)
            throw error
        }
        return (results, [try stopRecording(recording)])
    }

    /// Starts recording the screen into file, noted in the session's journal
    /// when the device has a session.
    public func startRecording(into file: URL) throws -> Recording {
        let recording = try ScreenRecorder().start(device, into: file)
        try session()?.journal.append(.recording(.recordingStarted, file: file))
        return recording
    }

    public func stopRecording(_ recording: Recording) throws -> URL {
        let file = try ScreenRecorder().stop(recording)
        try session()?.journal.append(.recording(.recordingStopped, file: file))
        return file
    }

    public static func newArtifactsDirectory() -> URL {
        XDGDirectories.artifacts.appending(path: Timestamp.directoryName(Date()))
    }
}
