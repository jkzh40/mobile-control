import Foundation

/// A command and the name its result carries.
public struct Step: Codable, Sendable, Equatable {
    public var id: String?
    public var command: Command

    public init(id: String? = nil, _ command: Command) {
        self.id = id
        self.command = command
    }

    enum Key: String, CodingKey { case id }

    /// The step's keys are the command's, plus `id`.
    public init(from decoder: any Decoder) throws {
        id = try decoder.container(keyedBy: Key.self).decodeIfPresent(String.self, forKey: .id)
        command = try Command(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try command.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encodeIfPresent(id, forKey: .id)
    }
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

/// A JSON automation plan: the app, how it starts, and the commands to run.
public struct Plan: Codable, Sendable, Equatable {
    public static let version = 2

    public var bundleIdentifier: String
    public var initialState: InitialState
    public var launchArguments: [String]
    public var launchEnvironment: [String: String]
    /// False turns off XCTest's idle waits once the app has started.
    public var waitsForIdle: Bool
    public var commands: [Step]

    public init(
        bundleIdentifier: String, initialState: InitialState = .activate, launchArguments: [String] = [],
        launchEnvironment: [String: String] = [:], waitsForIdle: Bool = true, commands: [Step]
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.initialState = initialState
        self.launchArguments = launchArguments
        self.launchEnvironment = launchEnvironment
        self.waitsForIdle = waitsForIdle
        self.commands = commands
    }

    enum Key: String, CodingKey {
        case version, bundleIdentifier, initialState, launchArguments, launchEnvironment, waitsForIdle, commands
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: c, debugDescription: "plan version \(version) is not \(Self.version)")
        }
        bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        initialState = try c.decodeIfPresent(InitialState.self, forKey: .initialState) ?? .activate
        launchArguments = try c.decodeIfPresent([String].self, forKey: .launchArguments) ?? []
        launchEnvironment = try c.decodeIfPresent([String: String].self, forKey: .launchEnvironment) ?? [:]
        waitsForIdle = try c.decodeIfPresent(Bool.self, forKey: .waitsForIdle) ?? true
        commands = try c.decode([Step].self, forKey: .commands)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try c.encode(initialState, forKey: .initialState)
        try c.encode(launchArguments, forKey: .launchArguments)
        try c.encode(launchEnvironment, forKey: .launchEnvironment)
        try c.encode(waitsForIdle, forKey: .waitsForIdle)
        try c.encode(commands, forKey: .commands)
    }

    /// The steps that start the app as initialState says, then run commands.
    public static func steps(
        _ commands: [Command], on bundleIdentifier: String, initialState: InitialState = .activate
    ) -> [Step] {
        Plan(bundleIdentifier: bundleIdentifier, initialState: initialState, commands: commands.map { Step($0) }).steps
    }

    /// The steps the runner plays: the initial state, idle waits turned off
    /// after it when asked, then the commands. Steps without an id get their
    /// position in the list.
    public var steps: [Step] {
        var prologue: [Step] = []
        switch initialState {
        case .launch:
            prologue.append(
                Step(
                    id: "launch",
                    .launch(
                        Launch(
                            bundleIdentifier: bundleIdentifier, arguments: launchArguments,
                            environment: launchEnvironment))))
        case .activate: prologue.append(Step(id: "activate", .activate(bundleIdentifier: bundleIdentifier)))
        case .none: prologue.append(Step(id: "target", .target(bundleIdentifier: bundleIdentifier)))
        }
        if !waitsForIdle { prologue.append(Step(id: "idle-waits-off", .idleWaits(enabled: false))) }
        let numbered = commands.enumerated().map { index, step in
            Step(id: step.id ?? "\(index + 1)-\(step.command.action)", step.command)
        }
        return prologue + numbered
    }
}
