import Foundation
import MobileControlKit

/// The devices of a plan with devices, by the plan's names, each with its
/// own session. It plays the plan's steps in order across the sessions.
public struct RunDevices: Sendable {
    public let automations: [String: Automation]

    public init(automations: [String: Automation]) {
        self.automations = automations
    }

    /// The device each of devices names, with the team given and the
    /// checkout at projectRoot. Throws when two names find one device: its
    /// session would play both parts.
    public static func configured(_ devices: [String: String], projectRoot: String?, team: String?) throws
        -> RunDevices
    {
        var automations: [String: Automation] = [:]
        for (name, device) in devices {
            automations[name] = try Automation.configured(projectRoot: projectRoot, device: device, team: team)
        }
        let names = automations.keys.sorted()
        for (index, name) in names.enumerated() {
            let identifier = automations[name]?.device.identifier
            if let other = names[..<index].first(where: { automations[$0]?.device.identifier == identifier }) {
                throw MobileControlError.message(
                    "the devices \(other) and \(name) are both \(automations[name]?.device.name ?? name)")
            }
        }
        return RunDevices(automations: automations)
    }

    /// Runs body with each device's session, as Automation.withSession
    /// finds or starts it, in the order of the devices' names.
    public func withSessions<T>(options: SessionOptions, _ body: ([String: SessionRecord]) throws -> T) throws -> T {
        func opening(_ names: ArraySlice<String>, _ sessions: [String: SessionRecord]) throws -> T {
            guard let name = names.first, let automation = automations[name] else { return try body(sessions) }
            return try automation.withSession(options: options) { session in
                try opening(names.dropFirst(), sessions.merging([name: session]) { $1 })
            }
        }
        return try opening(ArraySlice(automations.keys.sorted()), [:])
    }

    /// Plays planned, whose devices are these, and reports it. Every
    /// session starts before the first step plays. artifacts defaults to a
    /// new artifacts directory, which holds the files of every device.
    public func run(_ planned: PlanRun, options: SessionOptions, artifacts: URL? = nil) throws -> Report {
        let directory = artifacts ?? Automation.newArtifactsDirectory()
        return try withSessions(options: options) { sessions in
            var runners: [String: StepRunner] = [:]
            for (name, session) in sessions {
                guard let automation = automations[name] else { continue }
                runners[name] = StepRunner(
                    session: session, store: automation.launcher.store, artifacts: directory,
                    standIns: StandInLibraries(root: automation.launcher.layout.root))
            }
            let played = try StepRunner.run(planned, on: runners)
            return Report(
                devices: automations.mapValues(\.device.identifier), artifacts: directory, results: played.results,
                finally: played.finally)
        }
    }
}
