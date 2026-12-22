import Foundation
import MobileControlKit

/// CFNetwork's own HAR recording in a simulator. CFNetwork logs a HAR entry
/// for each request of a process to the unified log when three things hold:
/// its preference har-capture-global is a later date, the log keeps the
/// category HAR, and the process has get-task-allow. The network stand-in
/// answers get-task-allow for CFNetwork. See docs/stand-ins.md.
enum NetworkRecording {
    static let domain = "com.apple.CFNetwork"
    static let predicate = #"subsystem == "com.apple.CFNetwork" AND category == "HAR""#
    /// When a recording turned on, in seconds since 1970, so that har reads
    /// only the log written since then.
    static let startDomain = "dev.local.mobilecontrol.network"
    static let startKey = "recordingStarted"
    /// A recording that nothing turns off ends after a day, so a forgotten
    /// one stops filling the simulator's log.
    static let lifetime: TimeInterval = 86_400
    /// The longest body an entry keeps, in bytes. CFNetwork's own default
    /// keeps 1 KiB. A 5.3 MB response logs 1.1 MB at this limit, and
    /// `log show` reads it in 0.9 s.
    static let bodyLimit = 1 << 20
    /// What a device needs instead. Instruments records a development-signed
    /// app's requests on a device. It records no other app, since CFNetwork
    /// needs get-task-allow.
    static let onDevice =
        "run a plan on a development-signed app with `mobile-control run <plan> --trace Network`. Then write the HAR "
        + "with `mkdir -p har && xcrun xctrace export --input <the report's trace> --har --output har`"

    static func record(_ enabled: Bool, on simulator: String) throws {
        let spawn = ["xcrun", "simctl", "spawn", simulator]
        if enabled {
            let now = Date()
            try ProcessRunner.run(
                spawn + ["defaults", "write", domain, "har-capture-global", "-date", Self.dateText(now + lifetime)],
                capture: true)
            try ProcessRunner.run(
                spawn + ["defaults", "write", domain, "har-body-size-limit", "-int", String(bodyLimit)], capture: true)
            try ProcessRunner.run(
                spawn + ["defaults", "write", startDomain, startKey, "-int", String(Int(now.timeIntervalSince1970))],
                capture: true)
        } else {
            let deleted = try ProcessRunner.run(
                spawn + ["defaults", "delete", domain, "har-capture-global"], capture: true, check: false)
            // defaults exits 1 for a key that a recording never set.
            if deleted.status != 0, !deleted.standardError.contains("does not exist") {
                throw MobileControlError.message("defaults delete failed: \(deleted.standardError.prefix(300))")
            }
        }
        // The runtime's logging profile turns the category off.
        try ProcessRunner.run(
            spawn + ["log", "config", "--subsystem", domain, "--category", "HAR"]
                + (enabled ? ["--mode", "level:default,persist:default"] : ["--reset"]), capture: true)
        // A running app reads the preference again on this notification.
        try ProcessRunner.run(spawn + ["notifyutil", "-p", "com.apple.CFNetwork.har-capture-update"], capture: true)
    }

    /// The HAR of what CFNetwork logged since the recording turned on: the
    /// app's requests, or with nil every process's. Throws when it holds
    /// none, which names what a recording needs.
    static func archive(_ bundleIdentifier: String?, on device: DiscoveredDevice) throws -> Data {
        let spawn = ["xcrun", "simctl", "spawn", device.identifier]
        let started = try ProcessRunner.run(
            spawn + ["defaults", "read", startDomain, startKey], capture: true, check: false)
        guard started.status == 0,
            let seconds = Int(started.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            throw MobileControlError.message(
                "no network recording in \(device.name): turn it on with networkRecording before the requests")
        }
        let executable = try bundleIdentifier.map { app in
            guard let info = try InstalledApps.info(app, on: device) else {
                throw MobileControlError.message("\(app) is not installed on \(device.name)")
            }
            return info.executable
        }
        let shown = try ProcessRunner.run(
            spawn + ["log", "show", "--start", "@\(seconds)", "--style", "ndjson", "--predicate", predicate],
            capture: true)
        let entries = try entries(
            in: Data(shown.standardOutput.utf8), executable: executable, bundleIdentifier: bundleIdentifier)
        guard !entries.isEmpty else {
            let since = Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .omitted, time: .standard)
            throw MobileControlError.message(
                "CFNetwork recorded no request\(bundleIdentifier.map { " of \($0)" } ?? "") since \(since): "
                    + "launch the app with standIns [\"network\"] while the recording is on")
        }
        let archive: [String: Any] = [
            "log": ["version": "1.2", "creator": ["name": "mobile-control", "version": "1"], "entries": entries]
        ]
        return try JSONSerialization.data(
            withJSONObject: archive, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The HAR entries in `log show --style ndjson`'s lines, each with its
    /// process's name as _process. CFNetwork splits a long entry over
    /// several lines of one thread, each but the last marked incomplete.
    /// With executable, only that process's entries and the ones another
    /// process, such as nsurlsessiond, made for the app.
    static func entries(in log: Data, executable: String?, bundleIdentifier: String?) throws -> [[String: Any]] {
        struct Event: Decodable {
            let eventMessage: String?
            let threadID: Int?
            let processImagePath: String?
        }
        let marker = "<incomplete> "
        var pieces: [Int: String] = [:]
        var entries: [[String: Any]] = []
        for line in log.split(separator: UInt8(ascii: "\n")) {
            // log show ends with a summary line, which has no message.
            let event = try JSONDecoder().decode(Event.self, from: line)
            guard let message = event.eventMessage, let thread = event.threadID, let path = event.processImagePath
            else { continue }
            if message.hasPrefix(marker) {
                pieces[thread, default: ""] += message.dropFirst(marker.count)
                continue
            }
            let text = (pieces.removeValue(forKey: thread) ?? "") + message
            guard var entry = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw MobileControlError.message("CFNetwork logged a HAR entry that is not an object")
            }
            let process = URL(fileURLWithPath: path).lastPathComponent
            if let executable, process != executable,
                entry["_sourceApplicationBundleIdentifier"] as? String != bundleIdentifier
            {
                continue
            }
            entry["_process"] = process
            // HAR 1.2 has no -1 for these three, which a cached answer gets.
            if var timings = entry["timings"] as? [String: Any] {
                for phase in ["send", "wait", "receive"] where (timings[phase] as? Double).map({ $0 < 0 }) == true {
                    timings[phase] = 0
                }
                entry["timings"] = timings
            }
            entries.append(entry)
        }
        return entries
    }

    /// The date format that `defaults write -date` reads.
    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
