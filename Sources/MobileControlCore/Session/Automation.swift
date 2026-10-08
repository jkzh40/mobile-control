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
    /// checkout at projectRoot, or else the one ProjectLayout finds.
    public static func configured(projectRoot: String?, device: String?, team: String?) throws -> Automation {
        let config = try MobileControlConfigStore().load()
        return Automation(
            launcher: SessionLauncher(
                layout: try ProjectLayout.discover(explicit: projectRoot), team: team ?? config.team),
            device: try DeviceDiscovery.destination(device, config: config))
    }

    public func installedApps(matching query: String?) throws -> [InstalledApp] {
        InstalledApps.matching(query, in: try InstalledApps.list(on: device.identifier))
    }

    /// Plays steps and reports them. artifacts defaults to a new timestamped
    /// directory under the XDG state directory.
    public func run(_ steps: [Step], options: SessionOptions, artifacts: URL? = nil) throws -> Report {
        let directory = artifacts ?? Self.newArtifactsDirectory()
        if let running = try launcher.store.session(for: device.identifier) {
            if options.recordsVideo, !running.recordsVideo {
                throw MobileControlError.message(
                    "\(device.name)'s session records no video; stop it or start one with --video")
            }
            let results = try StepRunner(client: running.client, artifacts: directory).run(steps)
            return Report(device: device.identifier, artifacts: directory, results: results, videos: [])
        }
        let session = try launcher.start(on: device, options: options)
        let results: [StepResult]
        do {
            results = try StepRunner(client: session.client, artifacts: directory).run(steps)
        } catch {
            _ = try? launcher.stop(session, videosInto: nil)
            throw error
        }
        let videos = try launcher.stop(session, videosInto: directory)
        return Report(device: device.identifier, artifacts: directory, results: results, videos: videos)
    }

    public static func newArtifactsDirectory() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return XDGDirectories.artifacts.appending(path: formatter.string(from: Date()))
    }
}
