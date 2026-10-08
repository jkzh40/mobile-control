import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

extension CoordinateSpace: ExpressibleByArgument {}
extension SwipeDirection: ExpressibleByArgument {}
extension KeyName: ExpressibleByArgument {}

extension GestureVelocity: ExpressibleByArgument {
    public init?(argument: String) { self.init(argument) }
}

/// Which device, and how to build and sign the runner for it.
struct DestinationOptions: ParsableArguments {
    @Option(name: .customLong("project-root"), help: "The mobile-control checkout that holds MobileControl.xcodeproj.")
    var projectRoot: String?

    @Option(help: "Device or simulator name or UDID. Defaults to the configured device.")
    var device: String?

    @Option(help: "Apple development team ID. Defaults to the configured team.")
    var team: String?

    func automation() throws -> Automation {
        let config = try MobileControlConfigStore().load()
        let launcher = SessionLauncher(
            layout: try ProjectLayout.discover(explicit: projectRoot), team: team ?? config.team)
        return Automation(launcher: launcher, device: try DeviceDiscovery.destination(device, config: config))
    }
}

/// How a session started for one run behaves. A running session keeps its own.
struct SessionFlags: ParsableArguments {
    @Flag(help: "Reuse the device's last runner build when there is one.")
    var noBuild = false

    @Flag(help: "Record the screen. The recording lands in the artifacts directory when the session stops.")
    var video = false

    @Option(help: "Seconds without a request after which a session ends.")
    var idleTimeout: Double = 1800

    var options: SessionOptions { SessionOptions(reuseBuild: noBuild, recordsVideo: video, idleTimeout: idleTimeout) }
}

/// Runs steps and prints the report.
struct ExecutionOptions: ParsableArguments {
    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags

    @Option(help: "Artifacts directory. Defaults to a new one under $XDG_STATE_HOME/mobile-control/artifacts.")
    var output: String?

    @Flag(help: "Take a screenshot after the last step.")
    var screenshot = false

    /// Prints the report as JSON. Exits 1 when a step failed.
    func run(_ steps: [Step]) throws {
        let report = try execute(steps)
        try printJSON(report)
        if !report.succeeded { throw ExitCode.failure }
    }

    func execute(_ steps: [Step]) throws -> Report {
        let all = screenshot ? steps + [Step(id: "final", .screenshot)] : steps
        return try destination.automation().run(all, options: session.options, artifacts: output.map(absolute))
    }
}

/// The app a shortcut acts on, and what to do with it first.
struct TargetOptions: ParsableArguments {
    @Argument(help: "The installed app's bundle identifier.")
    var bundleIdentifier: String

    @Flag(help: "Terminate the app and launch it again first.")
    var freshLaunch = false

    @Flag(help: "Leave the app as it is: do not bring it forward.")
    var currentState = false

    func validate() throws {
        if freshLaunch, currentState { throw ValidationError("--fresh-launch and --current-state exclude each other") }
    }

    func steps(_ commands: Command...) -> [Step] {
        let initial: InitialState = freshLaunch ? .launch : currentState ? .none : .activate
        return Plan(bundleIdentifier: bundleIdentifier, initialState: initial, commands: commands.map { Step($0) })
            .steps
    }
}

struct SelectorOptions: ParsableArguments {
    @Option(name: .customLong("id"), help: "Exact accessibility identifier.")
    var identifier: String?

    @Option(help: "Exact accessibility label.")
    var label: String?

    @Option(help: "Exact accessibility value.")
    var value: String?

    @Option(name: .customLong("type"), help: "Element type, for example button or staticText.")
    var elementType = "any"

    @Option(help: "Zero-based index among the matches.")
    var index: Int?

    @Option(help: "Seconds to wait for the element to exist.")
    var timeout = 5.0

    func validate() throws {
        guard ElementTypeName(loosely: elementType) != nil else {
            throw ValidationError("unknown element type \(elementType)")
        }
    }

    /// Nil when no option names an element.
    var optionalQuery: ElementQuery? {
        identifier == nil && label == nil && value == nil && index == nil && elementType == "any" ? nil : query
    }

    var query: ElementQuery {
        ElementQuery(
            ElementSelector(
                type: ElementTypeName(loosely: elementType) ?? .any, identifier: identifier, label: label, value: value,
                index: index), timeout: timeout)
    }
}

func absolute(_ path: String) -> URL {
    URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        .standardizedFileURL
}

func printJSON(_ value: some Encodable) throws {
    FileHandle.standardOutput.write(try JSONEncoder.prettyPrinted.encode(value))
    FileHandle.standardOutput.write(Data("\n".utf8))
}
