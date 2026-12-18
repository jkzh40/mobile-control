import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

extension CoordinateSpace: ExpressibleByArgument {}
extension SwipeDirection: ExpressibleByArgument {}
extension KeyName: ExpressibleByArgument {}
extension DeviceOrientation: ExpressibleByArgument {}
extension DeviceButton: ExpressibleByArgument {}
extension Appearance: ExpressibleByArgument {}
extension SystemSurface: ExpressibleByArgument {}
extension PrivacyService: ExpressibleByArgument {}
extension PermissionChange.Access: ExpressibleByArgument {}

extension GestureVelocity: ExpressibleByArgument {
    public init?(argument: String) { self.init(argument) }
}

/// What a device option means, as Automation.configured resolves it.
let deviceHelp =
    "Device or simulator name or UDID. Defaults to the device of the one running session, else the configured device."

/// Which device, and how to build and sign the runner for it.
struct DestinationOptions: ParsableArguments {
    @Option(name: .customLong("project-root"), help: "The mobile-control checkout that holds MobileControl.xcodeproj.")
    var projectRoot: String?

    @Option(help: ArgumentHelp(deviceHelp))
    var device: String?

    @Option(help: "Apple development team ID. Defaults to the configured team.")
    var team: String?

    func automation(followsSessions: Bool = true) throws -> Automation {
        try Automation.configured(
            projectRoot: projectRoot, device: device, team: team, followsSessions: followsSessions)
    }
}

/// How a session a command starts behaves. A running session keeps its own.
struct SessionFlags: ParsableArguments {
    @Flag(help: "Build the runner even when a build matches its sources.")
    var rebuild = false

    @Option(
        help: """
            Seconds without a request after which a session this command starts ends. Defaults to 1800 for \
            session start and record start, and to 60 for the lingering session of any other command.
            """)
    var idleTimeout: Double?

    /// For a session that lasts until session stop.
    func options() -> SessionOptions {
        idleTimeout.map { SessionOptions(rebuild: rebuild, idleTimeout: $0) } ?? SessionOptions(rebuild: rebuild)
    }

    /// For a session a command starts for itself and the commands after it.
    func lingeringOptions() -> SessionOptions {
        SessionOptions(rebuild: rebuild, idleTimeout: idleTimeout ?? SessionOptions.lingerTimeout, lingers: true)
    }
}

/// Runs steps and prints the report.
struct ExecutionOptions: ParsableArguments {
    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags

    @Option(
        help: ArgumentHelp(
            "Artifacts directory. Defaults to a new one in the session's, or under "
                + "$XDG_STATE_HOME/mobile-control/artifacts without a session."))
    var output: String?

    @Flag(help: "Take a screenshot after the last step.")
    var screenshot = false

    @Flag(help: "Record the run into recording.mp4 in the artifacts directory.")
    var video = false

    @Option(help: "JPEG quality of the frames a video is made from, above 0 to 1.")
    var videoQuality = FrameRequest.defaultQuality

    func validate() throws {
        if video { _ = try videoRequest() }
    }

    private func videoRequest() throws -> FrameRequest {
        do {
            return try FrameRequest(quality: videoQuality)
        } catch {
            throw ValidationError(error.localizedDescription)
        }
    }

    /// Prints the report as JSON, each tree as compact text unless json is
    /// set. Exits 1 when a step failed.
    func run(_ steps: [Step], json: Bool = true) throws { try run(PlanRun(steps: steps), json: json) }

    func run(_ planned: PlanRun, json: Bool = true) throws {
        let report = try execute(planned)
        try printJSON(json ? report : report.compacted())
        if !report.succeeded { throw ExitCode.failure }
    }

    func execute(_ steps: [Step]) throws -> Report { try execute(PlanRun(steps: steps)) }

    func execute(_ planned: PlanRun) throws -> Report {
        try execute(planned, on: try destination.automation(), artifacts: output.map(absolute))
    }

    /// Runs one after another in one session. With several runs, each puts
    /// its files in a directory of --output named by its position and name.
    func execute(_ runs: [PlanRun], names: [String]) throws -> [Report] {
        guard runs.count > 1 else { return try runs.map(execute) }
        if video { for run in runs { try run.checkRecordable() } }
        let automation = try destination.automation()
        return try automation.withSession(options: session.lingeringOptions()) { _ in
            try zip(runs, names).enumerated().map { index, run in
                let name = "\(index + 1)-" + URL(fileURLWithPath: run.1).deletingPathExtension().lastPathComponent
                return try execute(
                    run.0, on: automation, artifacts: output.map { absolute($0).appending(path: name) })
            }
        }
    }

    /// Runs one after another in one session on automation's device, each
    /// with its files in its directory, inside --output or else a new
    /// directory in the session's. afterEach takes each run's position and
    /// report before the next run plays.
    func execute(
        _ runs: [PlanRun], directories: [String], on automation: Automation,
        afterEach: (Int, Report) throws -> Void = { _, _ in }
    ) throws -> [Report] {
        if video { for run in runs { try run.checkRecordable() } }
        return try automation.withSession(options: session.lingeringOptions()) { session in
            let parent = output.map(absolute) ?? session.newRunDirectory()
            return try zip(runs, directories).enumerated().map { index, run in
                let report = try execute(run.0, on: automation, artifacts: parent.appending(path: run.1))
                try afterEach(index, report)
                return report
            }
        }
    }

    private func execute(_ planned: PlanRun, on automation: Automation, artifacts: URL?) throws -> Report {
        var planned = planned
        if screenshot { planned.steps.append(Step(id: "final", .screenshot)) }
        let video = video ? try videoRequest() : nil
        return try StopSignals.during {
            try automation.run(planned, options: session.lingeringOptions(), video: video, artifacts: artifacts)
        }
    }
}

/// The values of a plan's variables: --var, then the environment.
struct VariableOptions: ParsableArguments {
    @Option(name: .customLong("var"), help: ArgumentHelp("A value for ${NAME} in the plan.", valueName: "NAME=value"))
    var assignments: [String] = []

    @Option(
        name: .customLong("secret"),
        help: ArgumentHelp("A variable whose value results show as ${NAME}.", valueName: "NAME"))
    var secrets: [String] = []

    func validate() throws {
        let values = try values()
        if let missing = secrets.first(where: { values[$0] == nil }) {
            throw ValidationError("--secret \(missing) has no value from --var or the environment")
        }
    }

    func values() throws -> [String: String] {
        var values = ProcessInfo.processInfo.environment
        for assignment in assignments {
            guard let equals = assignment.firstIndex(of: "="), equals != assignment.startIndex else {
                throw ValidationError("--var \(assignment) is not NAME=value")
            }
            values[String(assignment[..<equals])] = String(assignment[assignment.index(after: equals)...])
        }
        return values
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

    @Flag(
        help: """
            Launch the app again first, from the Mac, with its standard output and standard error going to \
            logs/<bundle-id>.console in the session directory.
            """)
    var console = false

    @Flag(help: "Leave out what an action changed on the screen, which costs a few snapshots after it.")
    var noChanges = false

    func validate() throws {
        if freshLaunch, currentState { throw ValidationError("--fresh-launch and --current-state exclude each other") }
        if console, currentState { throw ValidationError("--console and --current-state exclude each other") }
    }

    func plan(_ steps: [Step]) -> Plan {
        Plan(
            bundleIdentifier: bundleIdentifier,
            initialState: freshLaunch || console ? .launch : currentState ? .none : .activate, launchConsole: console,
            reportsChanges: noChanges ? false : Plan.interactiveReportsChanges,
            failureContext: Plan.interactiveFailureContext, commands: steps)
    }

    func steps(_ commands: Command...) -> [Step] { plan(commands.map { Step($0) }).steps }
}

/// An element of the tree, or text or an image on the screen, as a plan's
/// selector names it, under the same rules.
struct SelectorOptions: ParsableArguments {
    @Option(help: "A ref from the last tree, such as e12. Excludes the other element options.")
    var ref: String?

    @Option(name: .customLong("id"), help: "Exact accessibility identifier.")
    var identifier: String?

    @Option(name: .customLong("id-prefix"), help: "The start of the accessibility identifier.")
    var identifierPrefix: String?

    @Option(help: "Exact accessibility label.")
    var label: String?

    @Option(help: "Text the label holds, ignoring case.")
    var labelContains: String?

    @Option(help: "A regular expression the whole label matches.")
    var labelMatches: String?

    @Option(help: "Exact accessibility value.")
    var value: String?

    @Option(help: "Text the value holds, ignoring case.")
    var valueContains: String?

    @Option(help: "A regular expression the whole value matches.")
    var valueMatches: String?

    @Option(name: .customLong("type"), help: "Element type, for example button or staticText.")
    var elementType = "any"

    @Option(help: "The type of an ancestor to look inside, such as cell.")
    var withinType: String?

    @Option(help: "The exact identifier of an ancestor to look inside.")
    var withinId: String?

    @Option(help: "The exact label of an ancestor to look inside, such as a row's.")
    var withinLabel: String?

    @Option(help: "Text on the screen, found with OCR on a screenshot. Excludes the element options.")
    var text: String?

    @Option(help: "An image to find on the screen, such as an icon cropped from a screenshot.")
    var image: String?

    @Option(help: "The lowest text or image score that counts as a match, from 0 to 1.")
    var minimumScore: Double?

    @OptionGroup var region: RegionOptions

    @Option(help: "Zero-based index among the matches.")
    var index: Int?

    @Option(help: "Seconds to wait for the element to exist.")
    var timeout = 5.0

    func validate() throws {
        for type in [elementType, withinType].compactMap({ $0 }) where ElementTypeName(loosely: type) == nil {
            throw ValidationError("unknown element type \(type)")
        }
        guard timeout >= 0, timeout.isFinite else { throw ValidationError("--timeout must be 0 or more") }
        if index != nil, !selector.namesAnElement {
            throw ValidationError("--index picks among the matches of an element or a screen option")
        }
        guard selector.namesAnElement else { return }
        do {
            try selector.validate()
        } catch let error as CommandError {
            throw Self.validationError(error)
        }
    }

    static let flags: [ElementSelector.CodingKeys: String] = [
        .type: "--type", .identifier: "--id", .identifierPrefix: "--id-prefix", .label: "--label",
        .labelContains: "--label-contains", .labelMatches: "--label-matches", .value: "--value",
        .valueContains: "--value-contains", .valueMatches: "--value-matches",
        .within: "--within-type/--within-id/--within-label", .index: "--index", .ref: "--ref", .text: "--text",
        .image: "--image", .region: "--region", .space: "--region-space", .minimumScore: "--minimum-score",
    ]

    /// error, naming the flags instead of the plan's fields.
    static func validationError(_ error: CommandError) -> ValidationError {
        ValidationError(error.message { flags[$0] ?? $0.rawValue })
    }

    /// Nil when no option names an element.
    var optionalQuery: ElementQuery? { selector.namesAnElement ? ElementQuery(selector, timeout: timeout) : nil }

    /// The element the options name. Throws when they name none, which
    /// would match the app's first element.
    func query() throws -> ElementQuery {
        guard let query = optionalQuery else { throw Self.validationError(ElementSelector.namesNoElement) }
        return query
    }

    private var screen: ScreenTarget? {
        guard text != nil || image != nil || minimumScore != nil || region.frame != nil else { return nil }
        var screen = ScreenTarget(text: text, image: image.map { absolute($0).path })
        screen.region = region.frame
        if let space = region.space { screen.space = space }
        if let minimumScore { screen.minimumScore = minimumScore }
        return screen
    }

    private var selector: ElementSelector {
        var selector = ElementSelector(
            type: ElementTypeName(loosely: elementType) ?? .any, identifier: identifier, label: label, value: value,
            index: index)
        selector.identifierPrefix = identifierPrefix
        selector.labelContains = labelContains
        selector.labelMatches = labelMatches
        selector.valueContains = valueContains
        selector.valueMatches = valueMatches
        if withinType != nil || withinId != nil || withinLabel != nil {
            selector.within = ElementSelector(
                type: withinType.flatMap(ElementTypeName.init(loosely:)) ?? .any, identifier: withinId,
                label: withinLabel)
        }
        selector.ref = ref
        selector.screen = screen
        return selector
    }
}

func absolute(_ path: String) -> URL {
    URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        .standardizedFileURL
}

/// Pretty JSON for a terminal, compact JSON for a program.
func printJSON(_ value: some Encodable) throws {
    let encoder = isatty(STDOUT_FILENO) == 1 ? JSONEncoder.prettyPrinted : JSONEncoder.compact
    FileHandle.standardOutput.write(try encoder.encode(value))
    FileHandle.standardOutput.write(Data("\n".utf8))
}
