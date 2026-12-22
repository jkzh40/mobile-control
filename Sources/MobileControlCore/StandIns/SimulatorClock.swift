import Foundation
import MobileControlKit

/// The clock stand-in's controller. A simulator app reads the Mac's clock and
/// time zone, which nothing in the simulator can move for one app. Core
/// writes the moved clock to a state file in the simulator's data folder,
/// which StandIns/clock reads in the app, and then posts the notifications a
/// changed clock posts on a phone. See docs/stand-ins.md.
enum SimulatorClock {
    /// Posted after the state file changes, so that the library reads it again.
    static let changed = "dev.local.mobilecontrol.clock"
    /// What a phone posts when its clock or time zone changes. CoreFoundation
    /// and UIKit turn them into the notifications an app observes.
    static let clockSet = "com.apple.system.clock_set"
    static let timeZoneSet = "com.apple.system.timezone"
    static let significantTimeChange = "SignificantTimeChangeNotification"
    static let onDevice = "set the date and time zone in Settings > General > Date & Time"
    static let statePath = "Library/mobile-control/clock.json"

    /// The state file in a simulator's data folder, whether booted or not.
    static func stateFile(of simulator: String) throws -> URL {
        let folder = try ProcessRunner.run(
            ["xcrun", "simctl", "getenv", simulator, "SIMULATOR_SHARED_RESOURCES_DIRECTORY"], capture: true
        ).standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: folder).appending(path: statePath)
    }

    /// Applies change in the simulator, posts what changed and returns what
    /// the changed clock shows. A shut-down simulator runs no app to hear the
    /// posts, so it takes the change at its next boot.
    static func set(_ change: ClockChange, on simulator: String) throws -> String {
        let file = try stateFile(of: simulator)
        var state = try ClockState.read(file)
        let real = Date().timeIntervalSince1970
        let before = state.entry(for: change.bundleIdentifier)
        // A reset of every app's clock also ends the apps' own clocks.
        let endsOwnClocks = change.reset && change.bundleIdentifier == nil && !state.apps.isEmpty
        if endsOwnClocks { state.apps = [:] }
        state.set(try ClockState.applying(change, to: before, at: real), for: change.bundleIdentifier)
        let after = state.entry(for: change.bundleIdentifier)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try state.encoded().write(to: file, options: .atomic)
        let description = ClockState.describe(
            after, at: Date().timeIntervalSince1970, for: change.bundleIdentifier)
        guard try SimulatorControl.state(of: simulator) == "Booted" else { return description }

        let spawn = ["xcrun", "simctl", "spawn", simulator, "notifyutil"]
        try ProcessRunner.run(spawn + ["-p", changed], capture: true)
        let moved =
            endsOwnClocks || abs(ClockState.moved(after, real) - ClockState.moved(before, real)) > 0.5
            || after?.rate != before?.rate
        let zoned = endsOwnClocks || after?.zone != before?.zone
        // Posted after the library's own notification, in another process,
        // so that the app reads the new state before its frameworks read
        // the clock again.
        let posts = (moved ? [clockSet] : []) + (zoned ? [timeZoneSet] : [])
        if !posts.isEmpty {
            try ProcessRunner.run(spawn + (posts + [significantTimeChange]).flatMap { ["-p", $0] }, capture: true)
        }
        return description
    }
}

/// The state file that Core writes and StandIns/clock reads. A clock entry
/// moves the wall clock as moved(real) = real + offset + (rate - 1) * (real
/// - anchor), in seconds since 1970, and names a time zone. "device" holds
/// the clock of every app with the stand-in, and "apps" an app's own.
/// StandIns/clock/clock.json is its fixture.
struct ClockState: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var offset: Double
        /// A whole second of real time, since the library reads it as one.
        var anchor: Int
        var rate: Double
        var zone: String?
    }

    var device: Entry?
    var apps: [String: Entry] = [:]

    enum CodingKeys: String, CodingKey { case device, apps }

    init(device: Entry? = nil, apps: [String: Entry] = [:]) {
        self.device = device
        self.apps = apps
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decodeIfPresent(Entry.self, forKey: .device)
        apps = try c.decodeIfPresent([String: Entry].self, forKey: .apps) ?? [:]
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(device, forKey: .device)
        if !apps.isEmpty { try c.encode(apps, forKey: .apps) }
    }

    static func read(_ file: URL) throws -> ClockState {
        guard FileManager.default.fileExists(atPath: file.path) else { return ClockState() }
        return try JSONDecoder().decode(ClockState.self, from: Data(contentsOf: file))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    /// The clock an app sees, its own or else every app's, or with nil every app's.
    func entry(for bundleIdentifier: String?) -> Entry? {
        bundleIdentifier.flatMap { apps[$0] } ?? device
    }

    mutating func set(_ entry: Entry?, for bundleIdentifier: String?) {
        if let bundleIdentifier { apps[bundleIdentifier] = entry } else { device = entry }
    }

    static func moved(_ entry: Entry?, _ real: Double) -> Double {
        guard let entry else { return real }
        return real + entry.offset + (entry.rate - 1) * (real - Double(entry.anchor))
    }

    /// entry after change at the real time, or nil for the Mac's clock.
    static func applying(_ change: ClockChange, to entry: Entry?, at real: Double) throws -> Entry? {
        let start = change.reset ? nil : entry
        let zone = change.zone ?? start?.zone
        var shown = moved(start, real)
        var rate = start?.rate ?? 1
        if let now = change.now {
            let timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
            guard let date = ClockChange.date(now, in: timeZone) else {
                throw MobileControlError.message("\(now) is no time in \(timeZone.identifier)")
            }
            shown = date.timeIntervalSince1970
        }
        if let shift = change.shift.flatMap(ClockChange.seconds) { shown += shift }
        if let changed = change.rate { rate = changed }
        var result = start ?? Entry(offset: 0, anchor: Int(real.rounded(.down)), rate: 1)
        result.zone = zone
        if change.now != nil || change.shift != nil || change.rate != nil {
            let anchor = real.rounded(.down)
            result.anchor = Int(anchor)
            result.rate = rate
            result.offset = ((shown - anchor - rate * (real - anchor)) * 1000).rounded() / 1000
        }
        if result.zone == nil, abs(result.offset) < 0.001, result.rate == 1 { return nil }
        return result
    }

    static func describe(_ entry: Entry?, at real: Double, for bundleIdentifier: String?) -> String {
        let whose = bundleIdentifier.map { "\($0)'s clock" } ?? "the clock of apps with the clock stand-in"
        guard let entry else { return "\(whose) is the Mac's" }
        let zone = entry.zone.flatMap(TimeZone.init(identifier:)) ?? .current
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        let shown = Date(timeIntervalSince1970: moved(entry, real))
        let rate = entry.rate == 1 ? "" : entry.rate == 0 ? ", stopped" : ", rate \(entry.rate.formatted())"
        return "\(whose) shows \(formatter.string(from: shown)) in \(zone.identifier)\(rate)"
    }
}
