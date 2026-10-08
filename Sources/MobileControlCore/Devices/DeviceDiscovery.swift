import Foundation

public enum DeviceKind: String, Codable, Sendable {
    case physical
    case simulator
}

public struct DiscoveredDevice: Codable, Equatable, Sendable {
    public let name: String
    public let identifier: String
    public let kind: DeviceKind
    public let available: Bool
    public let operatingSystemVersion: String
}

public enum DeviceDiscovery {
    /// Physical devices from devicectl and simulators from simctl. Both answer
    /// in a fraction of a second, where `xcdevice list` takes about five.
    public static func list(currentDirectory: URL) throws -> [DiscoveredDevice] {
        let file = FileManager.default.temporaryDirectory.appending(
            path: "mobile-control-devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try ProcessRunner.run(
            ["xcrun", "devicectl", "list", "devices", "--json-output", file.path, "--quiet"],
            currentDirectory: currentDirectory, capture: true)
        let simulators = try ProcessRunner.run(
            ["xcrun", "simctl", "list", "devices", "--json"], currentDirectory: currentDirectory, capture: true)
        do {
            return sorted(
                try decodePhysical(Data(contentsOf: file)) + decodeSimulators(Data(simulators.standardOutput.utf8)))
        } catch {
            throw MobileControlError.message("devicectl or simctl returned invalid device data: \(error)")
        }
    }

    private struct DevicectlList: Decodable {
        struct Result: Decodable { let devices: [Device] }
        struct Device: Decodable { let properties: Properties }
        struct Properties: Decodable {
            let hardware: Hardware
            let state: State
            let software: Software?
            let connection: Connection?
        }
        struct Hardware: Decodable {
            let udid: String?
            let platform: String?
            let reality: String?
        }
        struct State: Decodable { let name: String? }
        struct Software: Decodable {
            struct Version: Decodable { let stringValue: String? }
            let osVersionNumber: Version?
        }
        struct Connection: Decodable { let transportType: String? }
        let result: Result
    }

    /// The iOS devices in `devicectl list devices` JSON. A device without a
    /// transport is not connected.
    public static func decodePhysical(_ data: Data) throws -> [DiscoveredDevice] {
        try JSONDecoder().decode(DevicectlList.self, from: data).result.devices.compactMap { device in
            let properties = device.properties
            guard properties.hardware.reality == "physical", properties.hardware.platform == "iOS",
                let udid = properties.hardware.udid
            else { return nil }
            let name = properties.state.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return DiscoveredDevice(
                name: name?.isEmpty == false ? name! : udid, identifier: udid, kind: .physical,
                available: properties.connection?.transportType != nil,
                operatingSystemVersion: properties.software?.osVersionNumber?.stringValue ?? "unknown")
        }
    }

    private struct SimctlList: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let isAvailable: Bool?
        }
        let devices: [String: [Device]]
    }

    /// The iOS simulators in `simctl list devices --json`, by runtime.
    public static func decodeSimulators(_ data: Data) throws -> [DiscoveredDevice] {
        let prefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
        return try JSONDecoder().decode(SimctlList.self, from: data).devices.flatMap { runtime, devices in
            guard runtime.hasPrefix(prefix) else { return [DiscoveredDevice]() }
            let version = runtime.dropFirst(prefix.count).replacingOccurrences(of: "-", with: ".")
            return devices.map {
                DiscoveredDevice(
                    name: $0.name, identifier: $0.udid, kind: .simulator, available: $0.isAvailable ?? false,
                    operatingSystemVersion: version)
            }
        }
    }

    private static func sorted(_ devices: [DiscoveredDevice]) -> [DiscoveredDevice] {
        devices.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.identifier < $1.identifier : order == .orderedAscending
        }
    }

    public static func matching(
        _ query: String?,
        in devices: [DiscoveredDevice]
    ) -> [DiscoveredDevice] {
        guard let query, !query.isEmpty else { return devices }
        return devices.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.identifier.localizedCaseInsensitiveContains(query)
        }
    }

    public static func resolve(
        _ query: String,
        in devices: [DiscoveredDevice]
    ) throws -> DiscoveredDevice {
        if let exactIdentifier = devices.first(where: {
            $0.identifier.caseInsensitiveCompare(query) == .orderedSame
        }) {
            return exactIdentifier
        }

        let exactNames = devices.filter {
            $0.name.caseInsensitiveCompare(query) == .orderedSame
        }
        if exactNames.count == 1, let exactName = exactNames.first {
            return exactName
        }

        let matches = matching(query, in: devices)
        guard matches.count == 1, let match = matches.first else {
            if matches.isEmpty {
                throw MobileControlError.message("no device matches `\(query)`")
            }
            let candidates = matches.map {
                "  \($0.name)  \($0.identifier)"
            }.joined(separator: "\n")
            throw MobileControlError.message(
                "device query `\(query)` is ambiguous; use a full name or UDID:\n"
                    + candidates
            )
        }
        return match
    }

    public static func resolveIdentifier(
        _ query: String,
        currentDirectory: URL
    ) throws -> String {
        try resolve(
            query,
            in: list(currentDirectory: currentDirectory)
        ).identifier
    }
}

public enum SimulatorControl {
    private struct List: Decodable {
        struct Device: Decodable {
            let udid: String
            let state: String
        }

        let devices: [String: [Device]]
    }

    static func state(
        of identifier: String,
        currentDirectory: URL
    ) throws -> String? {
        let result = try ProcessRunner.run(
            ["xcrun", "simctl", "list", "devices", "--json"],
            currentDirectory: currentDirectory,
            capture: true
        )
        do {
            let list = try JSONDecoder().decode(
                List.self,
                from: Data(result.standardOutput.utf8)
            )
            return list.devices.values.flatMap { $0 }
                .first { $0.udid == identifier }?.state
        } catch {
            throw MobileControlError.message(
                "simctl returned invalid device data: \(error)"
            )
        }
    }

    @discardableResult
    static func boot(
        _ identifier: String,
        currentState: String,
        currentDirectory: URL
    ) throws -> Bool {
        let started = currentState == "Shutdown"
        if started {
            try ProcessRunner.run(
                ["xcrun", "simctl", "boot", identifier],
                currentDirectory: currentDirectory,
                capture: true
            )
        }
        if currentState != "Booted" {
            try ProcessRunner.run(
                ["xcrun", "simctl", "bootstatus", identifier, "-b"],
                currentDirectory: currentDirectory,
                capture: true
            )
        }
        return started
    }

    static func shutdown(
        _ identifier: String,
        currentDirectory: URL
    ) throws {
        try ProcessRunner.run(
            ["xcrun", "simctl", "shutdown", identifier],
            currentDirectory: currentDirectory,
            capture: true
        )
    }
}

public enum DeviceActivation {
    private struct LockStateResponse: Decodable {
        struct Result: Decodable {
            let passcodeRequired: Bool
        }

        let result: Result
    }

    public static func activate(
        _ device: DiscoveredDevice,
        currentDirectory: URL
    ) throws -> String {
        guard device.available else {
            throw MobileControlError.message(
                "\(device.name) is currently unavailable"
            )
        }

        switch device.kind {
        case .simulator:
            guard
                let state = try SimulatorControl.state(
                    of: device.identifier,
                    currentDirectory: currentDirectory
                )
            else {
                throw MobileControlError.message(
                    "simctl could not find \(device.identifier)"
                )
            }
            let started = try SimulatorControl.boot(
                device.identifier,
                currentState: state,
                currentDirectory: currentDirectory
            )
            return started
                ? "booted \(device.name) (\(device.identifier))"
                : "\(device.name) is already booted (\(device.identifier))"

        case .physical:
            let lockState = try physicalLockState(
                device.identifier,
                currentDirectory: currentDirectory
            )
            guard !lockState.passcodeRequired else {
                throw MobileControlError.message(
                    "\(device.name) is reachable but requires manual wake or unlock; "
                        + "Xcode does not expose public remote unlock control"
                )
            }
            return "\(device.name) is reachable and unlocked (\(device.identifier))"
        }
    }

    private static func physicalLockState(
        _ identifier: String,
        currentDirectory: URL
    ) throws -> LockStateResponse.Result {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "mobile-control-lock-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        let output = directory.appending(path: "lock-state.json")
        try ProcessRunner.run(
            [
                "xcrun", "devicectl", "device", "info", "lockState",
                "--device", identifier,
                "--json-output", output.path,
                "--quiet",
            ],
            currentDirectory: currentDirectory
        )
        do {
            return try JSONDecoder().decode(
                LockStateResponse.self,
                from: Data(contentsOf: output)
            ).result
        } catch {
            throw MobileControlError.message(
                "devicectl returned invalid lock-state data: \(error)"
            )
        }
    }
}

extension DeviceDiscovery {
    /// The device query names, or the configured device when query is nil.
    public static func destination(_ query: String?, config: MobileControlConfig) throws -> DiscoveredDevice {
        guard let query = query ?? config.device, !query.isEmpty else {
            throw MobileControlError.message(
                "no device: pass --device, or run `mobile-control configure --device <name or UDID>`")
        }
        let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        return try resolve(query, in: list(currentDirectory: current))
    }
}
