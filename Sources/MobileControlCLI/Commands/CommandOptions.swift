import ArgumentParser
import Foundation
import MobileControlProtocol
import MobileVision

enum CoordinateSpace: String, ExpressibleByArgument {
    case points
    case pixels
    case normalized
}

enum GestureVelocity: String, ExpressibleByArgument {
    case slow
    case standard = "default"
    case fast
}

struct ConnectionOptions: ParsableArguments {
    @Option(
        name: .customLong("project-root"),
        help: "Path containing MobileControl.xcodeproj."
    )
    var projectRoot: String?

    @Option(help: "Destination device or simulator name or UDID.")
    var device: String?

    @Option(help: "Apple development team ID.")
    var team: String?

    func resolve() throws -> (ProjectLayout, String, String?) {
        let layout = try ProjectLayout.discover(explicit: projectRoot)
        let config = try MobileControlConfigStore().load()
        let resolvedDevice: String
        if let device {
            resolvedDevice = try DeviceDiscovery.resolveIdentifier(
                device,
                currentDirectory: layout.root
            )
        } else {
            guard let configuredDevice = config.device, !configuredDevice.isEmpty else {
                throw MobileControlError.message(
                    "no device configured; run `mobile-control configure "
                        + "--device <NAME_OR_UDID> --team <TEAM_ID>` or pass --device"
                )
            }
            resolvedDevice = configuredDevice
        }
        return (layout, resolvedDevice, team ?? config.team)
    }
}

struct ExecutionOptions: ParsableArguments {
    @OptionGroup var connection: ConnectionOptions

    @Flag(help: "Reuse the last build-for-testing for this destination.")
    var noBuild = false

    @Option(help: "Artifact output directory.")
    var output: String?

    @Flag(help: "Capture the final device screen after all actions.")
    var screenshot = false

    @Flag(help: "Retain and export Xcode's UI-test screen recording.")
    var video = false

    func executor() throws -> MobileControlExecutor {
        let (layout, device, team) = try connection.resolve()
        return MobileControlExecutor(layout: layout, device: device, team: team)
    }

    func execute(_ plan: AutomationPlan) throws {
        let executablePlan =
            screenshot
            ? plan.appending(
                AutomationCommand(
                    id: "final-screenshot",
                    action: "screenshot",
                    name: "screenshot.png"
                )
            )
            : plan
        let status = try executor().execute(
            plan: executablePlan,
            noBuild: noBuild,
            outputPath: output,
            recordVideo: video
        )
        if status != 0 {
            throw ExitCode.failure
        }
    }
}

struct TargetOptions: ParsableArguments {
    @Argument(help: "Installed target application's bundle identifier.")
    var bundleIdentifier: String

    @Flag(
        name: .customLong("fresh-launch"),
        help: "Terminate and relaunch instead of preserving the app process."
    )
    var freshLaunch = false

    @OptionGroup var execution: ExecutionOptions

    func plan(commands: [AutomationCommand]) -> AutomationPlan {
        AutomationPlan(
            bundleIdentifier: bundleIdentifier,
            initialState: freshLaunch ? "launch" : "activate",
            commands: commands
        )
    }
}

struct MobileVisionTargetOptions: ParsableArguments {
    @Argument(help: "Installed target application's bundle identifier.")
    var bundleIdentifier: String

    @Flag(
        name: .customLong("fresh-launch"),
        help: "Terminate and relaunch instead of preserving the app process."
    )
    var freshLaunch = false

    @Flag(
        name: .customLong("current-screen"),
        help: "Do not activate an app; analyze whatever is currently visible."
    )
    var currentScreen = false

    @OptionGroup var connection: ConnectionOptions

    @Flag(help: "Reuse the last build-for-testing for this destination.")
    var noBuild = false

    @Option(help: "Artifact output directory.")
    var output: String?

    @Flag(help: "Retain and export Xcode's UI-test screen recording.")
    var video = false

    func validate() throws {
        guard !(freshLaunch && currentScreen) else {
            throw ValidationError("--fresh-launch and --current-screen cannot be used together")
        }
    }

    func plan(commands: [AutomationCommand]) -> AutomationPlan {
        AutomationPlan(
            bundleIdentifier: bundleIdentifier,
            initialState: currentScreen ? "none" : (freshLaunch ? "launch" : "activate"),
            commands: commands
        )
    }
}

struct SelectorOptions: ParsableArguments {
    @Option(
        name: .customLong("id"),
        help: "Exact accessibility identifier."
    )
    var identifier: String?

    @Option(help: "Exact accessibility label.")
    var label: String?

    @Option(help: "Exact accessibility value.")
    var value: String?

    @Option(
        name: .customLong("type"),
        help: "XCUI element type."
    )
    var elementType = "any"

    @Option(help: "Zero-based match index.")
    var index: Int?

    @Option(help: "Element-existence timeout in seconds.")
    var timeout = 5.0

    var selector: ElementSelector {
        ElementSelector(
            type: elementType,
            identifier: identifier,
            label: label,
            value: value,
            index: index
        )
    }
}

struct MobileVisionOptions: ParsableArguments {
    @Flag(help: "Favor OCR speed over accuracy.")
    var fast = false

    @Option(
        name: .customLong("language"),
        help: "OCR language identifier; may be repeated, for example en-US."
    )
    var languages: [String] = []

    @Option(
        name: .customLong("minimum-text-height"),
        help: "Minimum text height as a fraction of the screenshot height."
    )
    var minimumTextHeight: Float = 0.006

    @Flag(name: .customLong("no-controls"), help: "Skip rectangle-based control candidates.")
    var noControls = false

    @Flag(name: .customLong("no-icons"), help: "Skip contour-based icon candidates.")
    var noIcons = false

    func validate() throws {
        guard minimumTextHeight >= 0, minimumTextHeight <= 1 else {
            throw ValidationError("--minimum-text-height must be between 0 and 1")
        }
    }

    var analyzer: MobileVisionAnalyzer {
        MobileVisionAnalyzer(
            configuration: MobileVisionConfiguration(
                recognitionLevel: fast ? .fast : .accurate,
                recognitionLanguages: languages,
                minimumTextHeight: minimumTextHeight,
                detectsControls: !noControls,
                detectsIcons: !noIcons
            )
        )
    }
}
