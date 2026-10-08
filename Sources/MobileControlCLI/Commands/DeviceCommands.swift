import ArgumentParser
import Foundation
import MobileControlCore

private var currentDirectory: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }

struct DevicesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devices", abstract: "List the iOS destinations Xcode knows.")

    @Argument(help: "Part of a device name or UDID.")
    var query: String?

    @Flag(help: "Hide unavailable devices.")
    var availableOnly = false

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        var devices = DeviceDiscovery.matching(query, in: try DeviceDiscovery.list(currentDirectory: currentDirectory))
        if availableOnly { devices = devices.filter(\.available) }
        if json { return try printJSON(devices) }
        for device in devices {
            print(
                "\(device.name)\n  \(device.identifier)  \(device.kind.rawValue), "
                    + "\(device.available ? "available" : "unavailable"), iOS \(device.operatingSystemVersion)")
        }
    }
}

struct ActivateDeviceCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activate-device", abstract: "Boot a simulator, or check that a device is reachable and unlocked.",
        aliases: ["wake"])

    @Argument(help: "Device name or UDID. Defaults to the configured device.")
    var device: String?

    func run() throws {
        let match = try DeviceDiscovery.destination(device, config: try MobileControlConfigStore().load())
        print(try DeviceActivation.activate(match, currentDirectory: currentDirectory))
    }
}

struct AppsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apps", abstract: "List installed apps and their bundle identifiers.")

    @Argument(help: "Part of an app name or bundle identifier.")
    var query: String?

    @Option(help: "Device name or UDID. Defaults to the configured device.")
    var device: String?

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        let target = try DeviceDiscovery.destination(device, config: try MobileControlConfigStore().load())
        let apps = InstalledApps.matching(
            query, in: try InstalledApps.list(on: target.identifier, currentDirectory: currentDirectory))
        if json { return try printJSON(apps) }
        for app in apps { print("\(app.name)\n  \(app.bundleIdentifier)") }
    }
}

struct ConfigureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "configure", abstract: "Save the default device and signing team.")

    @Option(help: "Device name or UDID.")
    var device: String?

    @Option(help: "Apple development team ID.")
    var team: String?

    func run() throws {
        let store = MobileControlConfigStore()
        var config = try store.load()
        if let device {
            config.device = try DeviceDiscovery.resolveIdentifier(device, currentDirectory: currentDirectory)
        }
        if let team { config.team = team }
        try store.save(config)
        print("wrote \(store.file.path)")
        print("device: \(config.device ?? "none")")
        print("team:   \(config.team ?? "Xcode's automatic signing")")
    }
}

struct BuildCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "build", abstract: "Build and sign the runner for the device.")

    @OptionGroup var destination: DestinationOptions

    func run() throws {
        let automation = try destination.automation()
        let build = RunnerBuild(
            layout: automation.launcher.layout, device: automation.device.identifier, team: automation.launcher.team)
        print(try build.build().path)
    }
}
