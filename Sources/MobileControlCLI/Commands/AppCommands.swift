import ArgumentParser
import Foundation
import MobileControlKit

// Commands that change which apps the device has. The Mac runs them with
// simctl or devicectl, with or without a session.

struct InstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install", abstract: "Install an app from a .app or .ipa on the Mac.")

    @Argument(help: "The .app or .ipa, built for the device or the Simulator.")
    var path: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "install", .install(path: absolute(path).path))]) }
}

struct UninstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "uninstall", abstract: "Remove an app and its data.")

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "uninstall", .uninstall(bundleIdentifier: bundleIdentifier))]) }
}

struct ResetAppCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reset-app", abstract: "Uninstall an app and install it again, which clears its data.",
        discussion: """
            Installs from --path, or on a simulator without it, from the installed bundle. A device needs --path: \
            devicectl cannot copy an installed app off the device.
            """)

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @Option(help: "The .app or .ipa to install again.")
    var path: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        try execution.run([
            Step(id: "reset-app", .resetApp(bundleIdentifier: bundleIdentifier, path: path.map { absolute($0).path }))
        ])
    }
}

// Simulator controls. simctl runs them from the Mac, with or without a
// session, and they fail on a device.

struct PushCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "push", abstract: "Deliver a push notification to an app, on a simulator.",
        discussion: #"The payload is a JSON object with an aps key, such as {"aps": {"alert": "Hello"}}."#)

    @Argument(help: "The app's bundle identifier.")
    var bundleIdentifier: String

    @Option(help: "The payload as JSON.")
    var payload: String?

    @Option(help: "A JSON file that holds the payload.")
    var file: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws {
        let push: PushPayload
        switch (payload, file) {
        case (let payload?, nil):
            do {
                push = .payload(try JSONDecoder().decode([String: JSONValue].self, from: Data(payload.utf8)))
            } catch {
                throw ValidationError("--payload is not a JSON object: \(error)")
            }
        case (nil, let file?): push = .path(absolute(file).path)
        default: throw ValidationError("give --payload or --file")
        }
        try execution.run([Step(id: "push", .push(bundleIdentifier: bundleIdentifier, push))])
    }
}

extension StatusBarOverride.BatteryState: ExpressibleByArgument {}

struct StatusBarCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status-bar", abstract: "Override what a simulator's status bar shows, or clear the overrides.")

    @Option(help: "A time such as 9:41, or an ISO date, which sets the date too.")
    var time: String?

    @Option(help: "From 0 to 100.")
    var batteryLevel: Int?

    @Option(help: "charging, charged or discharging.")
    var batteryState: StatusBarOverride.BatteryState?

    @Option(help: "From 0 to 3.")
    var wifiBars: Int?

    @Option(help: "From 0 to 4.")
    var cellularBars: Int?

    @Option(help: "The carrier's name.")
    var operatorName: String?

    @Flag(help: "Clear the overrides. Excludes the other options.")
    var clear = false

    @OptionGroup var execution: ExecutionOptions

    private var override: StatusBarOverride {
        StatusBarOverride(
            time: time, batteryLevel: batteryLevel, batteryState: batteryState, wifiBars: wifiBars,
            cellularBars: cellularBars, operatorName: operatorName)
    }

    func validate() throws {
        if clear {
            guard override == StatusBarOverride() else { throw ValidationError("--clear excludes the other options") }
            return
        }
        do {
            try override.validate()
        } catch let error as CommandError {
            throw ValidationError(error.message)
        }
    }

    func run() throws { try execution.run([Step(id: "status-bar", .statusBar(clear ? nil : override))]) }
}

struct ClipboardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clipboard", abstract: "Set or read a simulator's clipboard.",
        discussion: "With text, sets the clipboard. Without, prints the report with the clipboard's text.")

    @Argument(help: "The text to put on the clipboard.")
    var text: String?

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "clipboard", .clipboard(text))]) }
}

extension BiometricEvent: ExpressibleByArgument {}

struct BiometricCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "biometric", abstract: "Enroll a simulator in Face ID or Touch ID, or answer its prompt.",
        discussion: "match and fail answer the prompt in front, which shows once the app asks to authenticate.")

    @Argument(help: "enroll, unenroll, match or fail.")
    var event: BiometricEvent

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "biometric", .biometric(event))]) }
}

struct KeychainCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "keychain", abstract: "Reset a simulator's keychain.", subcommands: [Reset.self])

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove every item from a simulator's keychain.")

        @OptionGroup var execution: ExecutionOptions

        func run() throws { try execution.run([Step(id: "keychain", .resetKeychain)]) }
    }
}

struct AddMediaCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add-media", abstract: "Add photos, videos and contacts to a simulator's library.")

    @Argument(help: "Image, video and vCard files.")
    var paths: [String]

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "add-media", .addMedia(paths: paths.map { absolute($0).path }))]) }
}

extension ContentSize: ExpressibleByArgument {}

struct ContentSizeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "content-size", abstract: "Set a simulator's preferred content size, which it keeps.",
        discussion: "large is iOS's default.")

    @Argument(help: "\(ContentSize.allCases.map(\.rawValue).joined(separator: ", ")).")
    var size: ContentSize

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "content-size", .contentSize(size))]) }
}

struct IncreaseContrastCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "increase-contrast", abstract: "Turn a simulator's Increase Contrast on or off, which it keeps.")

    @Argument(help: "true or false.")
    var enabled: Bool

    @OptionGroup var execution: ExecutionOptions

    func run() throws { try execution.run([Step(id: "increase-contrast", .increaseContrast(enabled: enabled))]) }
}

struct NetworkCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "network", abstract: "Record a simulator app's requests as HAR, with CFNetwork's own recording.",
        discussion: """
            Only an app launched with the network stand-in is recorded: a plan's standIns ["network"], or a \
            launch step's. See docs/stand-ins.md.
            """,
        subcommands: [Record.self, HAR.self])

    struct Record: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Turn the simulator's recording on or off. It ends after a day without off.")

        @Argument(help: "true or false.")
        var enabled: Bool

        @OptionGroup var execution: ExecutionOptions

        func run() throws { try execution.run([Step(id: "network-recording", .networkRecording(enabled: enabled))]) }
    }

    struct HAR: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "har", abstract: "Write the requests recorded since the recording turned on as a HAR file.")

        @Argument(help: "The app whose requests to keep. Without it, every process's.")
        var bundleIdentifier: String?

        @OptionGroup var execution: ExecutionOptions

        func run() throws { try execution.run([Step(id: "har", .har(bundleIdentifier: bundleIdentifier))]) }
    }
}

struct ClockCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clock", abstract: "Move a simulator app's wall clock and time zone.",
        discussion: """
            Only an app launched with the clock stand-in follows: a plan's standIns ["clock"], or a launch step's. \
            The change applies in this order: --reset, --zone, --now, --shift, --rate. See docs/stand-ins.md.
            """)

    @Argument(help: "The app whose own clock changes. Without it, the clock of every app without its own.")
    var bundleIdentifier: String?

    @Flag(
        help: """
            Start from the Mac's time, rate and zone. Without an app, end each app's own clock too. \
            With an app alone, it follows the clock of every app again.
            """)
    var reset = false

    @Option(help: "A time zone identifier, such as Europe/Stockholm.")
    var zone: String?

    @Option(help: "An ISO date, such as 2027-03-28T01:59:50. Without an offset, local time in the clock's zone.")
    var now: String?

    @Option(help: "A signed amount such as +1d, -90m or +1h30m.")
    var shift: String?

    @Option(help: "Seconds of the app's clock per real second. 0 stops it.")
    var rate: Double?

    @OptionGroup var execution: ExecutionOptions

    private var change: ClockChange {
        ClockChange(bundleIdentifier: bundleIdentifier, reset: reset, zone: zone, now: now, shift: shift, rate: rate)
    }

    func validate() throws {
        do {
            try change.validate()
        } catch let error as CommandError {
            throw ValidationError(error.message)
        }
    }

    func run() throws { try execution.run([Step(id: "clock", .clock(change))]) }
}

extension DeviceStateChange.ThermalState: ExpressibleByArgument {}

struct DeviceStateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "device-state",
        abstract: "Set a simulator's Low Power Mode, thermal state and battery, or send a memory warning.",
        discussion: """
            The change applies in this order: --reset, --low-power-mode, --thermal-state, the battery, \
            --memory-warning. The simulator keeps the state until it shuts down. Only an app launched with the battery \
            stand-in reads the battery: a plan's standIns ["battery"], or a launch step's. See docs/stand-ins.md.
            """)

    @Flag(help: "Turn Low Power Mode off, the thermal state to nominal and the battery to none first.")
    var reset = false

    @Option(help: "true or false.")
    var lowPowerMode: Bool?

    @Option(help: "nominal, fair, serious or critical.")
    var thermalState: DeviceStateChange.ThermalState?

    @Option(help: "From 0 to 100.")
    var batteryLevel: Int?

    @Option(help: "charging, charged or discharging. Without it, discharging, or charged at 100.")
    var batteryState: StatusBarOverride.BatteryState?

    @Flag(help: "Send each app in the simulator a memory warning.")
    var memoryWarning = false

    @OptionGroup var execution: ExecutionOptions

    private var change: DeviceStateChange {
        DeviceStateChange(
            reset: reset, lowPowerMode: lowPowerMode, thermalState: thermalState, batteryLevel: batteryLevel,
            batteryState: batteryState, memoryWarning: memoryWarning)
    }

    func validate() throws {
        do {
            try change.validate()
        } catch let error as CommandError {
            throw ValidationError(error.message)
        }
    }

    func run() throws { try execution.run([Step(id: "device-state", .deviceState(change))]) }
}
