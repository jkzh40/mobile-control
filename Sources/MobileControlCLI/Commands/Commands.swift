import ArgumentParser
import Foundation
import MobileControlProtocol
import MobileVision

struct DevicesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devices",
        abstract: "List iOS destinations known to Xcode."
    )

    @Argument(help: "Optional device name or UDID search.")
    var query: String?

    @Flag(name: .customLong("available-only"), help: "Hide unavailable devices.")
    var availableOnly = false

    @Flag(help: "Print a JSON array instead of human-readable output.")
    var json = false

    mutating func run() throws {
        let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        var devices = DeviceDiscovery.matching(
            query,
            in: try DeviceDiscovery.list(currentDirectory: current)
        )
        if availableOnly {
            devices = devices.filter(\.available)
        }
        if json {
            FileHandle.standardOutput.write(try JSONEncoder.prettyPrinted.encode(devices))
            FileHandle.standardOutput.write(Data("\n".utf8))
            return
        }
        for device in devices {
            let availability = device.available ? "available" : "unavailable"
            print(
                "\(device.name)\n  \(device.identifier)  \(device.kind.rawValue), "
                    + "\(availability), iOS \(device.operatingSystemVersion)"
            )
        }
    }
}

struct ActivateDeviceCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activate-device",
        abstract: "Boot a simulator or verify a physical device is ready.",
        aliases: ["wake"]
    )

    @Argument(help: "Device name or UDID; defaults to the configured device.")
    var device: String?

    mutating func run() throws {
        let config = try MobileControlConfigStore().load()
        guard let query = device ?? config.device, !query.isEmpty else {
            throw MobileControlError.message(
                "no device specified; configure a default or pass a name or UDID"
            )
        }
        let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let match = try DeviceDiscovery.resolve(
            query,
            in: try DeviceDiscovery.list(currentDirectory: current)
        )
        print(
            try DeviceActivation.activate(
                match,
                currentDirectory: current
            )
        )
    }
}

struct AppsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apps",
        abstract: "List installed apps and their bundle identifiers."
    )

    @Argument(help: "Optional app name or bundle identifier search.")
    var query: String?

    @Option(help: "Destination device name or UDID; defaults to the configured device.")
    var device: String?

    @Flag(help: "Print a JSON array instead of human-readable output.")
    var json = false

    mutating func run() throws {
        let config = try MobileControlConfigStore().load()
        let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let resolvedDevice: String
        if let device {
            resolvedDevice = try DeviceDiscovery.resolveIdentifier(
                device,
                currentDirectory: current
            )
        } else {
            guard let configuredDevice = config.device, !configuredDevice.isEmpty else {
                throw MobileControlError.message(
                    "no device configured; run `mobile-control configure "
                        + "--device <NAME_OR_UDID>` or pass --device"
                )
            }
            resolvedDevice = configuredDevice
        }

        let apps = InstalledApps.matching(
            query,
            in: try InstalledApps.list(
                on: resolvedDevice,
                currentDirectory: current
            )
        )
        if json {
            FileHandle.standardOutput.write(try JSONEncoder.prettyPrinted.encode(apps))
            FileHandle.standardOutput.write(Data("\n".utf8))
            return
        }

        for app in apps {
            print("\(app.name)\n  \(app.bundleIdentifier)")
        }
    }
}

struct ConfigureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "configure",
        abstract: "Save global defaults for the destination and signing team."
    )

    @Option(help: "Destination device name or UDID.")
    var device: String?

    @Option(help: "Apple development team ID.")
    var team: String?

    mutating func run() throws {
        let store = MobileControlConfigStore()
        var config = try store.load()
        if let device {
            config.device = try DeviceDiscovery.resolveIdentifier(
                device,
                currentDirectory: URL(
                    fileURLWithPath: FileManager.default.currentDirectoryPath
                )
            )
        }
        if let team { config.team = team }
        guard let device = config.device, !device.isEmpty else {
            throw MobileControlError.message("configure requires --device on first use")
        }
        try store.save(config)
        print("wrote \(store.file.path)")
        print("device: \(device)")
        print("team:   \(config.team ?? "<Xcode automatic signing>")")
    }
}

struct BuildCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Build and sign the UI-test runner."
    )

    @OptionGroup var connection: ConnectionOptions

    mutating func run() throws {
        let (layout, device, team) = try connection.resolve()
        let path = try MobileControlExecutor(
            layout: layout,
            device: device,
            team: team
        ).buildForTesting()
        print(path.path)
    }
}

struct RunPlanCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Execute a JSON automation plan."
    )

    @Argument(help: "Path to a plan JSON file.")
    var plan: String

    @OptionGroup var execution: ExecutionOptions

    mutating func run() throws {
        let url = URL(
            fileURLWithPath: plan,
            relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        ).standardizedFileURL
        let decoded: AutomationPlan
        do {
            decoded = try JSONDecoder().decode(
                AutomationPlan.self,
                from: Data(contentsOf: url)
            )
        } catch {
            throw MobileControlError.message("cannot read plan \(url.path): \(error)")
        }
        guard decoded.version == 1 else {
            throw MobileControlError.message("plan.version must be 1")
        }
        try execution.execute(decoded)
    }
}

struct TreeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tree",
        abstract: "Dump an installed app's accessibility tree."
    )

    @OptionGroup var target: TargetOptions

    @Option(help: "Maximum hierarchy depth to include.")
    var maxDepth: Int?

    mutating func run() throws {
        let command = AutomationCommand(action: "tree", maxDepth: maxDepth)
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct TapCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tap",
        abstract: "Find and tap an accessibility element."
    )

    @OptionGroup var target: TargetOptions
    @OptionGroup var selection: SelectorOptions

    mutating func run() throws {
        let command = AutomationCommand(
            action: "tap",
            selector: selection.selector,
            timeout: selection.timeout
        )
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct TapAtCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tap-at",
        abstract: "Tap an exact device coordinate."
    )

    @OptionGroup var target: TargetOptions

    @Argument(help: "Horizontal coordinate in the selected coordinate space.")
    var x: Double

    @Argument(help: "Vertical coordinate in the selected coordinate space.")
    var y: Double

    @Option(help: "Coordinate space: points, pixels, or normalized.")
    var space: CoordinateSpace = .points

    mutating func run() throws {
        let command = AutomationCommand(
            action: "coordinateTap",
            x: x,
            y: y,
            coordinateSpace: space.rawValue
        )
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct TypeTextCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: "Find a field and type text."
    )

    @OptionGroup var target: TargetOptions

    @Argument(help: "Text to type into the selected element.")
    var text: String

    @OptionGroup var selection: SelectorOptions

    mutating func run() throws {
        let command = AutomationCommand(
            action: "type",
            selector: selection.selector,
            text: text,
            timeout: selection.timeout
        )
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct SwipeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "swipe",
        abstract: "Swipe the target application."
    )

    enum Direction: String, ExpressibleByArgument {
        case up, down, left, right
    }

    @OptionGroup var target: TargetOptions

    @Argument(help: "Swipe direction: up, down, left, or right.")
    var direction: Direction

    mutating func run() throws {
        let command = AutomationCommand(action: "swipe", direction: direction.rawValue)
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct SwipeFromCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "swipe-from",
        abstract: "Swipe between two exact device coordinates."
    )

    @OptionGroup var target: TargetOptions

    @Argument(help: "Starting horizontal coordinate.")
    var startX: Double

    @Argument(help: "Starting vertical coordinate.")
    var startY: Double

    @Argument(help: "Ending horizontal coordinate.")
    var endX: Double

    @Argument(help: "Ending vertical coordinate.")
    var endY: Double

    @Option(help: "Coordinate space: points, pixels, or normalized.")
    var space: CoordinateSpace = .points

    @Option(
        name: .customLong("press-duration"),
        help: "Seconds to hold the starting point before dragging."
    )
    var pressDuration = 0.05

    @Option(help: "Drag velocity: slow, default, or fast.")
    var velocity: GestureVelocity = .fast

    @Option(
        name: .customLong("hold-duration"),
        help: "Seconds to hold the ending point before release."
    )
    var holdDuration = 0.0

    mutating func validate() throws {
        guard pressDuration >= 0, holdDuration >= 0 else {
            throw ValidationError("gesture durations must be nonnegative")
        }
    }

    mutating func run() throws {
        let command = AutomationCommand(
            action: "coordinateSwipe",
            duration: pressDuration,
            x: startX,
            y: startY,
            endX: endX,
            endY: endY,
            coordinateSpace: space.rawValue,
            velocity: velocity.rawValue,
            holdDuration: holdDuration
        )
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct ScreenshotCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "screenshot",
        abstract: "Capture the target application."
    )

    @OptionGroup var target: TargetOptions

    @Option(help: "Attachment name.")
    var name = "mobile-control-screenshot"

    mutating func run() throws {
        let command = AutomationCommand(action: "screenshot", name: name)
        try target.execution.execute(target.plan(commands: [command]))
    }
}

struct SeeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "see",
        abstract: "Capture and parse the current screen with Apple Vision."
    )

    @OptionGroup var target: MobileVisionTargetOptions
    @OptionGroup var vision: MobileVisionOptions

    mutating func validate() throws {
        try target.validate()
        try vision.validate()
    }

    mutating func run() throws {
        let capture = try captureCurrentScreen(for: target)
        let result = try vision.analyzer.analyze(imageAt: capture)
        try writeJSON(result)
    }
}

struct FindCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "find",
        abstract: "Find visible text or a reference image on the current screen."
    )

    @OptionGroup var target: MobileVisionTargetOptions

    @Argument(help: "Text to find. Optional when --reference is supplied.")
    var query: String?

    @Option(help: "Path to a reference icon or image.")
    var reference: String?

    @Option(help: "Maximum number of ranked matches to return.")
    var limit = 10

    @Option(
        name: .customLong("minimum-score"),
        help: "Minimum fuzzy-text score between 0 and 1."
    )
    var minimumScore = 0.45

    @OptionGroup var vision: MobileVisionOptions

    mutating func validate() throws {
        try target.validate()
        try vision.validate()
        guard query?.isEmpty == false || reference?.isEmpty == false else {
            throw ValidationError("find requires a text query, --reference, or both")
        }
        guard limit > 0 else {
            throw ValidationError("--limit must be greater than zero")
        }
        guard minimumScore >= 0, minimumScore <= 1 else {
            throw ValidationError("--minimum-score must be between 0 and 1")
        }
    }

    mutating func run() throws {
        let capture = try captureCurrentScreen(for: target)
        let analyzer = vision.analyzer
        let analysis = try analyzer.analyze(imageAt: capture)
        let referenceURL = reference.map {
            URL(
                fileURLWithPath: $0,
                relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            ).standardizedFileURL
        }
        let result = try analyzer.find(
            query: query,
            referenceImageAt: referenceURL,
            in: analysis,
            screenshotAt: capture,
            minimumTextScore: minimumScore,
            limit: limit
        )
        try writeJSON(result)
    }
}

private func captureCurrentScreen(for target: MobileVisionTargetOptions) throws -> URL {
    let plan = target.plan(
        commands: [
            AutomationCommand(
                id: "mobile-vision-capture",
                action: "screenshot",
                name: "mobile-vision-screen.png"
            )
        ]
    )
    let (layout, device, team) = try target.connection.resolve()
    let result = try MobileControlExecutor(
        layout: layout,
        device: device,
        team: team
    ).executeDetailed(
        plan: plan,
        noBuild: target.noBuild,
        outputPath: target.output,
        recordVideo: target.video,
        emitReport: false
    )
    guard result.status == 0 else { throw ExitCode.failure }
    guard let screenshot = result.screenshots.first else {
        throw MobileControlError.message(
            "screen capture completed without an exported screenshot; inspect \(result.resultBundle.path)"
        )
    }
    return screenshot
}

private func writeJSON<T: Encodable>(_ value: T) throws {
    FileHandle.standardOutput.write(try JSONEncoder.prettyPrinted.encode(value))
    FileHandle.standardOutput.write(Data("\n".utf8))
}

struct AuditCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audit",
        abstract: "Run Apple's accessibility audit."
    )

    @OptionGroup var target: TargetOptions

    mutating func run() throws {
        let command = AutomationCommand(action: "audit")
        try target.execution.execute(target.plan(commands: [command]))
    }
}
