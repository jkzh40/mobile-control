import Foundation

/// A command, the name its result carries, whether its result reports
/// what it changed on the screen, what it reports when it fails, and what a
/// failure does to the run. Nil reportsChanges and failureContext take the
/// plan's.
public struct Step: Codable, Sendable, Equatable {
    /// The actions that take a screenshot to check their coordinates against.
    public static let screenshotActions: Set<String> = ["tapAt", "drag", "gesture"]
    /// The actions whose touch the runner synthesizes and stamps, which a
    /// measurement times from.
    public static let measureActions: Set<String> = ["tap", "doubleTap", "press", "tapAt", "gesture"]

    public var id: String?
    public var command: Command
    public var reportsChanges: Bool?
    /// False leaves out the pixels of an action that reports its changes,
    /// and the screen captures they cost. Nil and true report them.
    public var reportsPixels: Bool?
    public var failureContext: FailureContext?
    /// Whether a failure is reported as skipped, and the run goes on.
    public var optional: Bool
    public var retry: Retry?
    /// The screenshot the step's coordinates were read from. The step fails
    /// without touching the screen when the screen now differs there.
    public var screenshot: String?
    /// Whether the run times the screen's response to the step's touch.
    public var measure: Bool
    /// The longest response, in seconds, that the step passes with. It
    /// implies measure.
    public var maximumResponse: Double?
    /// Whether a plan added the step before its commands to set the app up.
    /// It is not coded: a plan's own steps are never prologue.
    public var isPrologue: Bool
    /// The name, from the plan's devices, of the device the step plays on.
    /// Nil in a plan without devices.
    public var device: String?

    public init(
        id: String? = nil, _ command: Command, reportsChanges: Bool? = nil, reportsPixels: Bool? = nil,
        failureContext: FailureContext? = nil, optional: Bool = false, retry: Retry? = nil, screenshot: String? = nil,
        measure: Bool = false,
        maximumResponse: Double? = nil, isPrologue: Bool = false, device: String? = nil
    ) {
        self.id = id
        self.device = device
        self.command = command
        self.reportsChanges = reportsChanges
        self.reportsPixels = reportsPixels
        self.failureContext = failureContext
        self.optional = optional
        self.retry = retry
        self.screenshot = screenshot
        self.measure = measure
        self.maximumResponse = maximumResponse
        self.isPrologue = isPrologue
    }

    public var measures: Bool { measure || maximumResponse != nil }

    enum Key: String, CodingKey, CaseIterable {
        case id, reportsChanges, reportsPixels, failureContext, optional, retry, screenshot, measure, maximumResponse
        case device
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        reportsChanges = try container.decodeIfPresent(Bool.self, forKey: .reportsChanges)
        reportsPixels = try container.decodeIfPresent(Bool.self, forKey: .reportsPixels)
        failureContext = try container.decodeIfPresent(FailureContext.self, forKey: .failureContext)
        optional = try container.decodeIfPresent(Bool.self, forKey: .optional) ?? false
        retry = try container.decodeIfPresent(Retry.self, forKey: .retry)
        screenshot = try container.decodeIfPresent(String.self, forKey: .screenshot)
        measure = try container.decodeIfPresent(Bool.self, forKey: .measure) ?? false
        maximumResponse = try container.decodeIfPresent(Double.self, forKey: .maximumResponse)
        device = try container.decodeIfPresent(String.self, forKey: .device)
        command = try Command(from: decoder, alongside: Set(Key.allCases.map(\.rawValue)))
        isPrologue = false
        if optional, case .runPlan = command {
            throw DecodingError.dataCorruptedError(
                forKey: .optional, in: container, debugDescription: "a runPlan step is not optional")
        }
        if retry != nil, !Retry.actions.contains(command.action) {
            throw DecodingError.dataCorruptedError(
                forKey: .retry, in: container,
                debugDescription:
                    "\(command.action) takes no retry: a repeat after a partial attempt could act twice. Retry "
                    + Retry.actions.sorted().joined(separator: ", "))
        }
        if retry?.whenUnchanged == true, !Retry.unchangedActions.contains(command.action) {
            throw DecodingError.dataCorruptedError(
                forKey: .retry, in: container,
                debugDescription:
                    "\(command.action) takes no whenUnchanged: only "
                    + Retry.unchangedActions.sorted().joined(separator: ", ") + " play again when nothing changed")
        }
        if reportsPixels != nil, !command.comparesPixels {
            throw DecodingError.dataCorruptedError(
                forKey: .reportsPixels, in: container,
                debugDescription: "\(command.action) takes no reportsPixels: it does not compare the screen's pixels")
        }
        if screenshot != nil, !Self.screenshotActions.contains(command.action) {
            throw DecodingError.dataCorruptedError(
                forKey: .screenshot, in: container,
                debugDescription:
                    "\(command.action) takes no screenshot: only tapAt, drag and gesture act at coordinates")
        }
        if let maximumResponse, !(maximumResponse > 0 && maximumResponse.isFinite) {
            throw DecodingError.dataCorruptedError(
                forKey: .maximumResponse, in: container, debugDescription: "maximumResponse must be above 0")
        }
        if measures, !Self.measureActions.contains(command.action) {
            throw DecodingError.dataCorruptedError(
                forKey: maximumResponse == nil ? .measure : .maximumResponse, in: container,
                debugDescription:
                    "\(command.action) is not measured: only "
                    + Self.measureActions.sorted().joined(separator: ", ")
                    + " touch the screen at a time the runner stamps")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try command.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encodeIfPresent(reportsChanges, forKey: .reportsChanges)
        try container.encodeIfPresent(reportsPixels, forKey: .reportsPixels)
        try container.encodeIfPresent(failureContext, forKey: .failureContext)
        if optional { try container.encode(optional, forKey: .optional) }
        try container.encodeIfPresent(retry, forKey: .retry)
        try container.encodeIfPresent(screenshot, forKey: .screenshot)
        if measure { try container.encode(measure, forKey: .measure) }
        try container.encodeIfPresent(maximumResponse, forKey: .maximumResponse)
        try container.encodeIfPresent(device, forKey: .device)
    }
}

/// How many more times a failed step plays, and the seconds it waits
/// before each. A step plays again only when its action did not run and the
/// app did not exit. With whenUnchanged, a tap also plays again when it ran
/// and its changes settled with nothing added, changed or removed: the app
/// ignored it, as Settings on an iPad did during a rotation.
public struct Retry: Codable, Sendable, Equatable {
    /// The actions whose repeat is safe: they only read the app, or they act
    /// once their target is found, and an attempt whose action ran is not
    /// repeated.
    public static let actions: Set<String> = [
        "wait", "waitGone", "exists", "assert", "assertTree", "assertLayout", "tap", "doubleTap", "press",
        "waitStable", "find", "compare", "waitScreen",
    ]
    /// The actions whose changes show whether the app took them.
    public static let unchangedActions: Set<String> = ["tap", "doubleTap", "press"]

    public var times: Int
    public var delay: Double
    public var whenUnchanged: Bool

    public init(times: Int, delay: Double = 0.5, whenUnchanged: Bool = false) {
        self.times = times
        self.delay = delay
        self.whenUnchanged = whenUnchanged
    }

    enum Key: String, CodingKey, CaseIterable { case times, delay, whenUnchanged }

    public init(from decoder: any Decoder) throws {
        try decoder.rejectUnknownKeys(Set(Key.allCases.map(\.rawValue)), in: "retry")
        let c = try decoder.container(keyedBy: Key.self)
        times = try c.decode(Int.self, forKey: .times)
        delay = try c.decodeIfPresent(Double.self, forKey: .delay) ?? 0.5
        whenUnchanged = try c.decodeIfPresent(Bool.self, forKey: .whenUnchanged) ?? false
        guard times >= 1 else {
            throw DecodingError.dataCorruptedError(forKey: .times, in: c, debugDescription: "times must be 1 or more")
        }
        guard delay >= 0, delay.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: .delay, in: c, debugDescription: "delay must be 0 or more")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(times, forKey: .times)
        try c.encode(delay, forKey: .delay)
        if whenUnchanged { try c.encode(whenUnchanged, forKey: .whenUnchanged) }
    }
}

/// What a failed step that looks at the app adds to its result, so that the
/// caller need not read the screen in another call.
public enum FailureContext: String, Codable, Sendable {
    /// The interactive tree, and the elements closest to the step's
    /// selector. A screenshot when the tree shows nothing.
    case tree
    case screenshot
    case none
}

/// What a plan does with its app before its commands.
public enum InitialState: String, Codable, Sendable {
    /// Keep the running process, launching it when it is not running.
    case activate
    /// Terminate and launch a fresh process.
    case launch
    /// Leave the app as it is.
    case none
}

public struct Plan: Codable, Sendable, Equatable {
    public static let version = 27

    /// Whether steps report what they changed on the screen when nothing
    /// says. A plan file does not, since a replay checks its steps' results
    /// and the changes cost snapshots after each action. A shortcut or a tool
    /// call does, so that its caller need not read the tree again.
    public static let fileReportsChanges = false
    public static let interactiveReportsChanges = true
    /// A replay's failure needs a person to look anyway, and an agent reads
    /// the context instead of another call.
    public static let fileFailureContext = FailureContext.none
    public static let interactiveFailureContext = FailureContext.tree

    public var bundleIdentifier: String
    public var initialState: InitialState
    public var launchArguments: [String]
    public var launchEnvironment: [String: String]
    /// With initialState launch, the simulator stand-ins the app loads.
    public var standIns: [String]
    /// With initialState launch, writes the app's standard output and
    /// standard error to the session's console file.
    public var launchConsole: Bool
    /// False turns off XCTest's idle waits once the app has started.
    public var waitsForIdle: Bool
    /// Whether each step that acts on the app reports what it changed on the
    /// screen, unless the step says otherwise.
    public var reportsChanges: Bool
    /// What each step adds to its result when it fails, unless the step says
    /// otherwise.
    public var failureContext: FailureContext
    public var commands: [Step]
    /// Steps played after the commands, whether they succeed or fail, such
    /// as a clearLocation that undoes a location.
    public var finally: [Step]
    /// The devices a plan drives in one run, by the name its steps give,
    /// each a device name or UDID. Empty for a plan that plays on the run's
    /// one device.
    public var devices: [String: String]

    public init(
        bundleIdentifier: String, initialState: InitialState = .activate, launchArguments: [String] = [],
        launchEnvironment: [String: String] = [:], standIns: [String] = [], launchConsole: Bool = false,
        waitsForIdle: Bool = true,
        reportsChanges: Bool = fileReportsChanges, failureContext: FailureContext = fileFailureContext,
        commands: [Step], finally: [Step] = [], devices: [String: String] = [:]
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.initialState = initialState
        self.launchArguments = launchArguments
        self.launchEnvironment = launchEnvironment
        self.standIns = standIns
        self.launchConsole = launchConsole
        self.waitsForIdle = waitsForIdle
        self.reportsChanges = reportsChanges
        self.failureContext = failureContext
        self.commands = commands
        self.finally = finally
        self.devices = devices
    }

    enum Key: String, CodingKey, CaseIterable {
        case version, bundleIdentifier, initialState, launchArguments, launchEnvironment, standIns, launchConsole
        case waitsForIdle, reportsChanges, failureContext, commands, finally, devices
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        try decoder.rejectUnknownKeys(Set(Key.allCases.map(\.rawValue)), in: "the plan")
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: c, debugDescription: "plan version \(version) is not \(Self.version)")
        }
        bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        initialState = try c.decodeIfPresent(InitialState.self, forKey: .initialState) ?? .activate
        launchArguments = try c.decodeIfPresent([String].self, forKey: .launchArguments) ?? []
        launchEnvironment = try c.decodeIfPresent([String: String].self, forKey: .launchEnvironment) ?? [:]
        standIns = try c.decodeIfPresent([String].self, forKey: .standIns) ?? []
        if !standIns.isEmpty, initialState != .launch {
            throw DecodingError.dataCorruptedError(
                forKey: .standIns, in: c, debugDescription: "standIns needs initialState launch")
        }
        launchConsole = try c.decodeIfPresent(Bool.self, forKey: .launchConsole) ?? false
        if launchConsole, initialState != .launch {
            throw DecodingError.dataCorruptedError(
                forKey: .launchConsole, in: c, debugDescription: "launchConsole needs initialState launch")
        }
        waitsForIdle = try c.decodeIfPresent(Bool.self, forKey: .waitsForIdle) ?? true
        reportsChanges = try c.decodeIfPresent(Bool.self, forKey: .reportsChanges) ?? Self.fileReportsChanges
        failureContext =
            try c.decodeIfPresent(FailureContext.self, forKey: .failureContext) ?? Self.fileFailureContext
        commands = try c.decode([Step].self, forKey: .commands)
        finally = try c.decodeIfPresent([Step].self, forKey: .finally) ?? []
        devices = try c.decodeIfPresent([String: String].self, forKey: .devices) ?? [:]
        if finally.contains(where: { if case .runPlan = $0.command { true } else { false } }) {
            throw DecodingError.dataCorruptedError(
                forKey: .finally, in: c, debugDescription: "a finally step does not run a plan")
        }
        do {
            try checkIds()
            try Self.checkDevices(commands + finally, devices: devices)
        } catch let error as CommandError {
            throw DecodingError.dataCorruptedError(forKey: .commands, in: c, debugDescription: error.message)
        }
    }

    /// Throws when two steps the plan plays share an id, its own or one of
    /// the prologue's: results, files and the journal are named by it.
    public func checkIds() throws { try Self.checkIds(steps + finallySteps) }

    public static func checkIds(_ steps: [Step]) throws {
        var seen = Set<String>()
        for case let id? in steps.map(\.id) where !seen.insert(id).inserted {
            throw CommandError("two steps have the id \(id)")
        }
    }

    /// Throws when a plan with devices has a step that names none of them,
    /// or a plan without devices has a step that names one. A step that
    /// plays on its own device makes the order across devices explicit.
    public static func checkDevices(_ steps: [Step], devices: [String: String]) throws {
        let names = devices.keys.sorted().joined(separator: ", ")
        for step in steps {
            let name = step.id ?? step.command.action
            switch (step.device, devices.isEmpty) {
            case (nil, true): continue
            case (let device?, true):
                throw CommandError("\(name) names the device \(device), but the plan has no devices")
            case (nil, false):
                throw CommandError("\(name) names no device: each step of a plan with devices names one of \(names)")
            case (let device?, false) where devices[device] == nil:
                throw CommandError("\(name) names the device \(device), which is not one of \(names)")
            default: continue
            }
        }
    }

    /// Throws when a step retries whenUnchanged without reporting its
    /// changes, which decide the retry. steps have the plan's reportsChanges.
    public static func checkRetries(_ steps: [Step]) throws {
        for step in steps where step.retry?.whenUnchanged == true && step.reportsChanges != true {
            throw CommandError(
                "\(step.id ?? step.command.action) retries whenUnchanged, which reads its changes: give it or the plan reportsChanges: true"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try c.encode(initialState, forKey: .initialState)
        try c.encode(launchArguments, forKey: .launchArguments)
        try c.encode(launchEnvironment, forKey: .launchEnvironment)
        if !standIns.isEmpty { try c.encode(standIns, forKey: .standIns) }
        if launchConsole { try c.encode(true, forKey: .launchConsole) }
        try c.encode(waitsForIdle, forKey: .waitsForIdle)
        try c.encode(reportsChanges, forKey: .reportsChanges)
        try c.encode(failureContext, forKey: .failureContext)
        try c.encode(commands, forKey: .commands)
        if !finally.isEmpty { try c.encode(finally, forKey: .finally) }
        if !devices.isEmpty { try c.encode(devices, forKey: .devices) }
    }

    /// The steps that start the app as initialState says, then run commands.
    public static func steps(
        _ commands: [Command], on bundleIdentifier: String, initialState: InitialState = .activate,
        reportsChanges: Bool = interactiveReportsChanges
    ) -> [Step] {
        Plan(
            bundleIdentifier: bundleIdentifier, initialState: initialState, reportsChanges: reportsChanges,
            failureContext: interactiveFailureContext, commands: commands.map { Step($0) }
        ).steps
    }

    /// The steps the runner plays: the prologue, which starts the app as
    /// initialState says and sets idle waits as waitsForIdle says, then the
    /// commands. Each run sets idle waits, since the runner keeps them
    /// between runs. Steps without an id get their position among the
    /// commands, and steps without reportsChanges or failureContext get the
    /// plan's. The prologue reports no changes and no failure context.
    /// With devices, the prologue plays on each device in the order of
    /// their names, each step's id after the device's name and a slash.
    public var steps: [Step] {
        let prologue = [startStep, Step(id: "idle-waits", .idleWaits(enabled: waitsForIdle), isPrologue: true)]
        guard !devices.isEmpty else { return prologue + commandSteps }
        return devices.keys.sorted().flatMap { device in
            prologue.map { step in
                var step = step
                step.id = "\(device)/\(step.id ?? step.command.action)"
                step.device = device
                return step
            }
        } + commandSteps
    }

    public var startStep: Step {
        switch initialState {
        case .launch:
            Step(
                id: "launch",
                .launch(
                    Launch(
                        bundleIdentifier: bundleIdentifier, arguments: launchArguments, environment: launchEnvironment,
                        console: launchConsole, standIns: standIns)), isPrologue: true)
        case .activate: Step(id: "activate", .activate(bundleIdentifier: bundleIdentifier), isPrologue: true)
        case .none: Step(id: "target", .target(bundleIdentifier: bundleIdentifier), isPrologue: true)
        }
    }

    public var commandSteps: [Step] { numbered(commands, prefix: "") }

    public var finallySteps: [Step] { numbered(finally, prefix: "finally-") }

    private func numbered(_ steps: [Step], prefix: String) -> [Step] {
        steps.enumerated().map { index, step in
            Step(
                id: step.id ?? "\(prefix)\(index + 1)-\(step.command.action)", step.command,
                reportsChanges: step.reportsChanges ?? reportsChanges, reportsPixels: step.reportsPixels,
                failureContext: step.failureContext ?? failureContext, optional: step.optional, retry: step.retry,
                screenshot: step.screenshot, measure: step.measure, maximumResponse: step.maximumResponse,
                device: step.device)
        }
    }
}
