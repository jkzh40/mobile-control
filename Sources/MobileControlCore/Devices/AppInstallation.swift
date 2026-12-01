import Foundation

/// Installs and removes apps with simctl on a simulator and devicectl on a
/// device, without the runner.
enum AppInstallation {
    /// Installs the .app or .ipa at path.
    static func install(_ path: String, on device: DiscoveredDevice) throws {
        if device.kind == .simulator {
            try ProcessRunner.run(["xcrun", "simctl", "install", device.identifier, path], capture: true)
        } else {
            try ProcessRunner.run(
                ["xcrun", "devicectl", "device", "install", "app", "--device", device.identifier, path, "--quiet"],
                capture: true)
        }
    }

    static func uninstall(_ bundleIdentifier: String, on device: DiscoveredDevice) throws {
        if device.kind == .simulator {
            try ProcessRunner.run(["xcrun", "simctl", "uninstall", device.identifier, bundleIdentifier], capture: true)
        } else {
            try ProcessRunner.run(
                [
                    "xcrun", "devicectl", "device", "uninstall", "app", "--device", device.identifier,
                    bundleIdentifier, "--quiet",
                ], capture: true)
        }
    }

    /// Uninstalls the app and installs it from path, or on a simulator
    /// without a path, from a copy of its installed bundle. devicectl cannot
    /// copy an installed app off a device, so a device needs path.
    static func reset(_ bundleIdentifier: String, from path: String?, on device: DiscoveredDevice) throws {
        if let path {
            let found = try Self.bundleIdentifier(at: path)
            guard found == bundleIdentifier else {
                throw MobileControlError.message("\(path) holds \(found), not \(bundleIdentifier)")
            }
            try uninstall(bundleIdentifier, on: device)
            try install(path, on: device)
            return
        }
        guard device.kind == .simulator else {
            throw MobileControlError.message(
                "resetApp on a device needs the path of the app to install again: devicectl cannot copy an "
                    + "installed app off the device")
        }
        let installed = try ProcessRunner.run(
            ["xcrun", "simctl", "get_app_container", device.identifier, bundleIdentifier, "app"], capture: true
        ).standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = FileManager.default.temporaryDirectory.appending(path: "mobile-control-reset-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appending(path: URL(fileURLWithPath: installed).lastPathComponent)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: installed), to: copy)
        try uninstall(bundleIdentifier, on: device)
        try install(copy.path, on: device)
    }

    /// The CFBundleIdentifier of a .app, or of the app in an .ipa's Payload.
    static func bundleIdentifier(at path: String) throws -> String {
        guard path.hasSuffix(".ipa") else { return try identifier(in: URL(fileURLWithPath: path), of: path) }
        let directory = FileManager.default.temporaryDirectory.appending(path: "mobile-control-ipa-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try ProcessRunner.run(
            ["unzip", "-q", path, "Payload/*.app/Info.plist", "-d", directory.path], capture: true)
        let payload = directory.appending(path: "Payload")
        guard
            let app = try FileManager.default.contentsOfDirectory(atPath: payload.path).first(where: {
                $0.hasSuffix(".app")
            })
        else { throw MobileControlError.message("\(path) holds no app in Payload") }
        return try identifier(in: payload.appending(path: app), of: path)
    }

    private static func identifier(in app: URL, of path: String) throws -> String {
        let plist = (try? Data(contentsOf: app.appending(path: "Info.plist"))).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil)
        }
        guard let identifier = (plist as? [String: Any])?["CFBundleIdentifier"] as? String else {
            throw MobileControlError.message("\(path) is not an app with a bundle identifier")
        }
        return identifier
    }
}
