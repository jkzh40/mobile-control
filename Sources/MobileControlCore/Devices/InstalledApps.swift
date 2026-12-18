import Foundation

public struct InstalledApp: Codable, Equatable, Sendable {
    public let name: String
    public let bundleIdentifier: String
}

public struct AppInfo: Codable, Equatable, Sendable {
    /// The name that the log gives the app's process.
    public var executable: String
}

public enum InstalledApps {
    private struct DeviceResponse: Decodable {
        struct Result: Decodable { let apps: [App] }

        struct App: Decodable {
            let name: String?
            let bundleIdentifier: String?
        }

        let result: Result
    }

    public static func list(on device: String) throws -> [InstalledApp] {
        if let simulatorState = try SimulatorControl.state(of: device) {
            return try listSimulatorApps(on: device, initialState: simulatorState)
        }
        return try listDeviceApps(on: device)
    }

    /// The app's details, nil when the device does not have it. System apps
    /// count. A simulator must be booted.
    static func info(_ bundleIdentifier: String, on device: DiscoveredDevice) throws -> AppInfo? {
        if device.kind == .simulator {
            let result = try ProcessRunner.run(
                ["xcrun", "simctl", "appinfo", device.identifier, bundleIdentifier], capture: true, check: false)
            // simctl's exit status for an identifier with no app: ESRCH.
            if result.status == ESRCH { return nil }
            let plist =
                result.status == 0
                ? try? PropertyListSerialization.propertyList(from: Data(result.standardOutput.utf8), format: nil)
                : nil
            guard let executable = (plist as? [String: Any])?["CFBundleExecutable"] as? String else {
                throw MobileControlError.message(
                    "simctl appinfo failed (\(result.status)): \(result.standardError.prefix(300))")
            }
            return AppInfo(executable: executable)
        }
        let executables = try Devicectl.json(
            [
                "device", "info", "apps", "--device", device.identifier, "--bundle-id", bundleIdentifier,
                "--include-all-apps",
            ], decode: executableNames)
        return executables[bundleIdentifier].map(AppInfo.init)
    }

    /// The app's version and build, as "1.2 (34)", nil when the device does
    /// not have it. A simulator must be booted.
    public static func version(_ bundleIdentifier: String, on device: DiscoveredDevice) throws -> String? {
        if device.kind == .simulator {
            let result = try ProcessRunner.run(
                ["xcrun", "simctl", "appinfo", device.identifier, bundleIdentifier], capture: true, check: false)
            if result.status == ESRCH { return nil }
            guard result.status == 0,
                let plist = try PropertyListSerialization.propertyList(
                    from: Data(result.standardOutput.utf8), format: nil) as? [String: Any]
            else {
                throw MobileControlError.message(
                    "simctl appinfo failed (\(result.status)): \(result.standardError.prefix(300))")
            }
            return versionText(plist["CFBundleShortVersionString"] as? String, plist["CFBundleVersion"] as? String)
        }
        struct Apps: Decodable {
            struct Result: Decodable { let apps: [App] }
            struct App: Decodable {
                let bundleIdentifier: String?
                let version: String?
                let bundleVersion: String?
            }
            let result: Result
        }
        let apps = try Devicectl.json(
            [
                "device", "info", "apps", "--device", device.identifier, "--bundle-id", bundleIdentifier,
                "--include-all-apps",
            ], decode: { try JSONDecoder().decode(Apps.self, from: $0).result.apps })
        return apps.first { $0.bundleIdentifier == bundleIdentifier }.map { versionText($0.version, $0.bundleVersion) }
    }

    private static func versionText(_ version: String?, _ build: String?) -> String {
        [version, build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
    }

    /// Each app's executable by its bundle identifier, from `devicectl device
    /// info apps`. The executable is taken to be named as its bundle, which
    /// the log's process column matches.
    static func executableNames(_ data: Data) throws -> [String: String] {
        struct Apps: Decodable {
            struct Result: Decodable { let apps: [App] }
            struct App: Decodable {
                let bundleIdentifier: String?
                let url: String?
            }
            let result: Result
        }
        var names: [String: String] = [:]
        for app in try JSONDecoder().decode(Apps.self, from: data).result.apps {
            guard let bundleIdentifier = app.bundleIdentifier, let url = app.url.flatMap(URL.init(string:)) else {
                continue
            }
            names[bundleIdentifier] = url.deletingPathExtension().lastPathComponent
        }
        return names
    }

    private static func listDeviceApps(on device: String) throws -> [InstalledApp] {
        try Devicectl.json(
            ["device", "info", "apps", "--device", device, "--include-all-apps"], decode: decodeDeviceApps)
    }

    private static func listSimulatorApps(on device: String, initialState: String) throws -> [InstalledApp] {
        let shouldShutdown = try SimulatorControl.boot(device, currentState: initialState)
        defer { if shouldShutdown { try? SimulatorControl.shutdown(device) } }

        let result = try ProcessRunner.run(["xcrun", "simctl", "listapps", device], capture: true)
        do {
            return try decodeSimulatorApps(Data(result.standardOutput.utf8))
        } catch {
            throw MobileControlError.message("simctl returned invalid app data: \(error)")
        }
    }

    public static func decodeDeviceApps(_ data: Data) throws -> [InstalledApp] {
        let response = try JSONDecoder().decode(DeviceResponse.self, from: data)
        return sorted(
            response.result.apps.compactMap { app in
                guard let bundleIdentifier = app.bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
                let name: String
                if let appName = app.name, !appName.isEmpty { name = appName } else { name = bundleIdentifier }
                return InstalledApp(name: name, bundleIdentifier: bundleIdentifier)
            })
    }

    public static func decodeSimulatorApps(_ data: Data) throws -> [InstalledApp] {
        let propertyList = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let dictionary = propertyList as? [String: Any] else {
            throw MobileControlError.message("expected a property-list dictionary")
        }
        return sorted(
            dictionary.compactMap { bundleIdentifier, value in
                guard !bundleIdentifier.isEmpty, let metadata = value as? [String: Any] else { return nil }
                let name =
                    metadata["CFBundleDisplayName"] as? String ?? metadata["CFBundleName"] as? String
                    ?? bundleIdentifier
                return InstalledApp(name: name, bundleIdentifier: bundleIdentifier)
            })
    }

    private static func sorted(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.sorted {
            let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
            return comparison == .orderedSame
                ? $0.bundleIdentifier < $1.bundleIdentifier : comparison == .orderedAscending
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

extension SessionRecord {
    /// The app's details from installedApps, or from the device, which
    /// installedApps then keeps. Nil when the device does not have it.
    mutating func appInfo(_ bundleIdentifier: String) throws -> AppInfo? {
        if let known = installedApps[bundleIdentifier] { return known }
        let info = try InstalledApps.info(bundleIdentifier, on: device)
        installedApps[bundleIdentifier] = info
        return info
    }
}
