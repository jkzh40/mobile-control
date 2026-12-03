import ArgumentParser
import Foundation
import MobileControlCore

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
        var devices = DeviceDiscovery.matching(query, in: try DeviceDiscovery.list())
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

    @Option(help: ArgumentHelp(deviceHelp))
    var device: String?

    func run() throws {
        let match = try Automation.configured(projectRoot: nil, device: device, team: nil).device
        print(try DeviceActivation.activate(match))
    }
}

struct AppsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apps", abstract: "List installed apps and their bundle identifiers.")

    @Argument(help: "Part of an app name or bundle identifier.")
    var query: String?

    @Option(help: ArgumentHelp(deviceHelp))
    var device: String?

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        let automation = try Automation.configured(projectRoot: nil, device: device, team: nil)
        let apps = try automation.installedApps(matching: query)
        if apps.isEmpty {
            let name = automation.device.name
            note(query.map { "no installed app on \(name) matches `\($0)`" } ?? "no installed apps on \(name)")
        }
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
            config.device = try DeviceDiscovery.resolveIdentifier(device)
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
            layout: automation.launcher.layout, device: automation.device, team: automation.launcher.team)
        print(try build.build().path)
    }
}
