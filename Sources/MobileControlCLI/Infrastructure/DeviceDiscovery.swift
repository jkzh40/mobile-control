import Foundation

enum DeviceKind: String, Codable {
    case physical
    case simulator
}

struct DiscoveredDevice: Codable, Equatable {
    let name: String
    let identifier: String
    let kind: DeviceKind
    let available: Bool
    let operatingSystemVersion: String
}

enum DeviceDiscovery {
    private struct XCDevice: Decodable {
        let name: String?
        let identifier: String?
        let platform: String?
        let simulator: Bool?
        let available: Bool?
        let operatingSystemVersion: String?
    }

    static func list(currentDirectory: URL) throws -> [DiscoveredDevice] {
        let result = try ProcessRunner.run(
            ["xcrun", "xcdevice", "list"],
            currentDirectory: currentDirectory,
            capture: true
        )
        do {
            return try decode(Data(result.standardOutput.utf8))
        } catch {
            throw MobileControlError.message("xcdevice returned invalid data: \(error)")
        }
    }

    static func decode(_ data: Data) throws -> [DiscoveredDevice] {
        let devices = try JSONDecoder().decode([XCDevice].self, from: data)
        return devices.compactMap { device in
            guard let platform = device.platform,
                [
                    "com.apple.platform.iphoneos",
                    "com.apple.platform.iphonesimulator",
                ].contains(platform),
                let identifier = device.identifier,
                !identifier.isEmpty
            else {
                return nil
            }
            let trimmedName = device.name?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name: String
            if let trimmedName, !trimmedName.isEmpty {
                name = trimmedName
            } else {
                name = identifier
            }
            return DiscoveredDevice(
                name: name,
                identifier: identifier,
                kind: device.simulator == true ? .simulator : .physical,
                available: device.available ?? false,
                operatingSystemVersion: device.operatingSystemVersion ?? "unknown"
            )
        }.sorted {
            let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
            return comparison == .orderedSame
                ? $0.identifier < $1.identifier
                : comparison == .orderedAscending
        }
    }

    static func matching(
        _ query: String?,
        in devices: [DiscoveredDevice]
    ) -> [DiscoveredDevice] {
        guard let query, !query.isEmpty else { return devices }
        return devices.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.identifier.localizedCaseInsensitiveContains(query)
        }
    }

    static func resolve(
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

    static func resolveIdentifier(
        _ query: String,
        currentDirectory: URL
    ) throws -> String {
        try resolve(
            query,
            in: list(currentDirectory: currentDirectory)
        ).identifier
    }
}

enum SimulatorControl {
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

enum DeviceActivation {
    private struct LockStateResponse: Decodable {
        struct Result: Decodable {
            let passcodeRequired: Bool
        }

        let result: Result
    }

    static func activate(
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
