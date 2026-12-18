import Foundation

/// What leaks found in the app at the end of a repeated run.
public struct LeaksSummary: Codable, Sendable, Equatable {
    public var leaks: Int
    public var bytes: Int
    /// leaks' whole report.
    public var file: String
}

/// How a repeated run reads an app's memory: the simulator's tools, or a
/// test's stand-ins.
public struct MemoryProbe {
    public var pid: (_ app: String) throws -> Int32?
    public var footprint: (_ pid: Int32, _ json: URL) throws -> Int
    public var leaks: (_ pid: Int32, _ file: URL) throws -> LeaksSummary

    public static func simulator(_ simulator: DiscoveredDevice) -> MemoryProbe {
        MemoryProbe(
            pid: { try AppMemory.pid(of: $0, on: simulator) }, footprint: AppMemory.footprint(of:json:),
            leaks: AppMemory.leaks(of:into:))
    }
}

/// The memory of an app on a simulator, whose processes are the Mac's, so
/// that footprint and leaks read them. A device's are out of their reach.
public enum AppMemory {
    /// The pid of app on the simulator, nil when it does not run.
    public static func pid(of app: String, on simulator: DiscoveredDevice) throws -> Int32? {
        let listed = try ProcessRunner.run(
            ["xcrun", "simctl", "spawn", simulator.identifier, "launchctl", "list"], capture: true)
        return pid(of: app, inLaunchctlList: listed.standardOutput)
    }

    /// A line reads `<pid>\t<status>\tUIKitApplication:<app>[<hex>][rb-legacy]`,
    /// with - for the pid of a job that does not run.
    static func pid(of app: String, inLaunchctlList list: String) -> Int32? {
        for line in list.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 3, fields[2].hasPrefix("UIKitApplication:\(app)[") else { continue }
            return Int32(fields[0])
        }
        return nil
    }

    /// The process's footprint in bytes. footprint's JSON goes to file.
    public static func footprint(of pid: Int32, json file: URL) throws -> Int {
        try ProcessRunner.run(["footprint", "--json", file.path, String(pid)], capture: true)
        return try footprint(inJSON: Data(contentsOf: file), pid: pid)
    }

    private struct FootprintJSON: Decodable {
        struct Process: Decodable {
            let pid: Int32
            let footprint: Int
        }
        let bytesPerUnit: Int
        let processes: [Process]

        enum CodingKeys: String, CodingKey {
            case bytesPerUnit = "bytes per unit"
            case processes
        }
    }

    static func footprint(inJSON data: Data, pid: Int32) throws -> Int {
        let json = try JSONDecoder().decode(FootprintJSON.self, from: data)
        guard let process = json.processes.first(where: { $0.pid == pid }) else {
            throw MobileControlError.message("footprint reported no footprint for process \(pid)")
        }
        return process.footprint * json.bytesPerUnit
    }

    /// Runs leaks on the process and writes its report to file.
    public static func leaks(of pid: Int32, into file: URL) throws -> LeaksSummary {
        // leaks exits 1 when it finds leaks, and above 1 when it cannot read the process.
        let result = try ProcessRunner.run(["leaks", String(pid)], capture: true, check: false)
        guard result.status <= 1 else {
            throw MobileControlError.commandFailed(
                command: ["leaks", String(pid)], status: result.status, output: result.standardError)
        }
        try Data(result.standardOutput.utf8).write(to: file)
        guard let summary = summary(inLeaksReport: result.standardOutput, file: file) else {
            throw MobileControlError.message("leaks wrote no summary line to \(file.path)")
        }
        return summary
    }

    /// From the line `Process 51130: 2 leaks for 64 total leaked bytes.`
    static func summary(inLeaksReport report: String, file: URL) -> LeaksSummary? {
        for line in report.split(separator: "\n")
        where line.hasPrefix("Process ") && line.contains(" for ") && line.contains(" total leaked bytes") {
            let words = line.split(separator: " ")
            guard
                let leaks = words.firstIndex(where: { $0 == "leaks" || $0 == "leak" }).flatMap({ Int(words[$0 - 1]) }),
                let bytes = words.firstIndex(of: "total").flatMap({ Int(words[$0 - 1]) })
            else { continue }
            return LeaksSummary(leaks: leaks, bytes: bytes, file: file.path)
        }
        return nil
    }
}
