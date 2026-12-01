import Foundation

public struct InstalledApp: Codable, Equatable, Sendable {
    public let name: String
    public let bundleIdentifier: String
}

public enum InstalledApps {
    private struct DeviceResponse: Decodable {
        struct Result: Decodable {
            let apps: [App]
        }

        struct App: Decodable {
            let name: String?
            let bundleIdentifier: String?
        }

        let result: Result
    }

    public static func list(on device: String) throws -> [InstalledApp] {
        if let simulatorState = try SimulatorControl.state(
            of: device
        ) {
            return try listSimulatorApps(
                on: device,
                initialState: simulatorState
            )
        }
        return try listDeviceApps(on: device)
    }

    /// Whether the device has the app, system apps included. A simulator
    /// must be booted.
    public static func contains(_ bundleIdentifier: String, on device: DiscoveredDevice) throws -> Bool {
        if device.kind == .simulator {
            let result = try ProcessRunner.run(
                ["xcrun", "simctl", "appinfo", device.identifier, bundleIdentifier], capture: true, check: false)
            if result.status == 0 { return true }
            // simctl's exit status for an identifier with no app: ESRCH.
            if result.status == ESRCH { return false }
            throw MobileControlError.message(
                "simctl appinfo failed (\(result.status)): \(result.standardError.prefix(300))")
        }
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "mobile-control-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appending(path: "apps.json")
        try ProcessRunner.run(
            [
                "xcrun", "devicectl", "device", "info", "apps", "--device", device.identifier,
                "--bundle-id", bundleIdentifier, "--include-all-apps", "--json-output", output.path, "--quiet",
            ], capture: true)
        return try !decodeDeviceApps(Data(contentsOf: output)).isEmpty
    }

    private static func listDeviceApps(
        on device: String
    ) throws -> [InstalledApp] {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "mobile-control-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        let output = directory.appending(path: "apps.json")
        try ProcessRunner.run(
            [
                "xcrun", "devicectl", "device", "info", "apps",
                "--device", device,
                "--include-all-apps",
                "--json-output", output.path,
                "--quiet",
            ]
        )

        do {
            return try decodeDeviceApps(Data(contentsOf: output))
        } catch {
            throw MobileControlError.message(
                "devicectl returned invalid app data: \(error)"
            )
        }
    }

    private static func listSimulatorApps(
        on device: String,
        initialState: String
    ) throws -> [InstalledApp] {
        let shouldShutdown = try SimulatorControl.boot(
            device,
            currentState: initialState
        )
        defer {
            if shouldShutdown {
                try? SimulatorControl.shutdown(
                    device
                )
            }
        }

        let result = try ProcessRunner.run(
            ["xcrun", "simctl", "listapps", device],
            capture: true
        )
        do {
            return try decodeSimulatorApps(Data(result.standardOutput.utf8))
        } catch {
            throw MobileControlError.message(
                "simctl returned invalid app data: \(error)"
            )
        }
    }

    public static func decodeDeviceApps(_ data: Data) throws -> [InstalledApp] {
        let response = try JSONDecoder().decode(DeviceResponse.self, from: data)
        return sorted(
            response.result.apps.compactMap { app in
                guard let bundleIdentifier = app.bundleIdentifier,
                    !bundleIdentifier.isEmpty
                else {
                    return nil
                }
                let name: String
                if let appName = app.name, !appName.isEmpty {
                    name = appName
                } else {
                    name = bundleIdentifier
                }
                return InstalledApp(name: name, bundleIdentifier: bundleIdentifier)
            }
        )
    }

    public static func decodeSimulatorApps(_ data: Data) throws -> [InstalledApp] {
        let propertyList = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        )
        guard let dictionary = propertyList as? [String: Any] else {
            throw MobileControlError.message("expected a property-list dictionary")
        }
        return sorted(
            dictionary.compactMap { bundleIdentifier, value in
                guard !bundleIdentifier.isEmpty,
                    let metadata = value as? [String: Any]
                else {
                    return nil
                }
                let name =
                    metadata["CFBundleDisplayName"] as? String
                    ?? metadata["CFBundleName"] as? String
                    ?? bundleIdentifier
                return InstalledApp(name: name, bundleIdentifier: bundleIdentifier)
            }
        )
    }

    private static func sorted(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.sorted {
            let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
            return comparison == .orderedSame
                ? $0.bundleIdentifier < $1.bundleIdentifier
                : comparison == .orderedAscending
        }
    }

    public static func matching(_ query: String?, in apps: [InstalledApp]) -> [InstalledApp] {
        guard let query, !query.isEmpty else { return apps }
        return apps.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }
}
