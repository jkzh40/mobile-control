import Foundation

public struct AutomationPlan: Codable, Sendable {
    public let version: Int
    public let bundleIdentifier: String
    public var initialState: String?
    public var launchArguments: [String]?
    public var launchEnvironment: [String: String]?
    /// False turns off XCTest's wait for the app to idle before and after each
    /// action, so commands start on time while the app animates or renders.
    public var waitsForIdle: Bool?
    public let commands: [AutomationCommand]

    public init(
        version: Int = 1,
        bundleIdentifier: String,
        initialState: String? = "activate",
        launchArguments: [String]? = nil,
        launchEnvironment: [String: String]? = nil,
        waitsForIdle: Bool? = nil,
        commands: [AutomationCommand]
    ) {
        self.version = version
        self.bundleIdentifier = bundleIdentifier
        self.initialState = initialState
        self.launchArguments = launchArguments
        self.launchEnvironment = launchEnvironment
        self.waitsForIdle = waitsForIdle
        self.commands = commands
    }

    public func appending(_ command: AutomationCommand) -> AutomationPlan {
        AutomationPlan(
            version: version,
            bundleIdentifier: bundleIdentifier,
            initialState: initialState,
            launchArguments: launchArguments,
            launchEnvironment: launchEnvironment,
            waitsForIdle: waitsForIdle,
            commands: commands + [command]
        )
    }
}

public struct AutomationCommand: Codable, Sendable {
    public var id: String?
    public let action: String
    public var selector: ElementSelector?
    public var text: String?
    public var direction: String?
    public var timeout: Double?
    public var duration: Double?
    public var x: Double?
    public var y: Double?
    public var endX: Double?
    public var endY: Double?
    public var coordinateSpace: String?
    public var normalized: Bool?
    public var velocity: String?
    public var holdDuration: Double?
    public var maxDepth: Int?
    public var name: String?
    /// The fingers of a `gesture`: each finger's path, in order of time.
    public var touches: [[TouchSample]]?

    public init(
        id: String? = nil,
        action: String,
        selector: ElementSelector? = nil,
        text: String? = nil,
        direction: String? = nil,
        timeout: Double? = nil,
        duration: Double? = nil,
        x: Double? = nil,
        y: Double? = nil,
        endX: Double? = nil,
        endY: Double? = nil,
        coordinateSpace: String? = nil,
        normalized: Bool? = nil,
        velocity: String? = nil,
        holdDuration: Double? = nil,
        maxDepth: Int? = nil,
        name: String? = nil,
        touches: [[TouchSample]]? = nil
    ) {
        self.id = id
        self.action = action
        self.selector = selector
        self.text = text
        self.direction = direction
        self.timeout = timeout
        self.duration = duration
        self.x = x
        self.y = y
        self.endX = endX
        self.endY = endY
        self.coordinateSpace = coordinateSpace
        self.normalized = normalized
        self.velocity = velocity
        self.holdDuration = holdDuration
        self.maxDepth = maxDepth
        self.name = name
        self.touches = touches
    }
}

public struct ElementSelector: Codable, Sendable {
    public var type: String?
    public var identifier: String?
    public var label: String?
    public var value: String?
    public var index: Int?

    public init(
        type: String? = nil,
        identifier: String? = nil,
        label: String? = nil,
        value: String? = nil,
        index: Int? = nil
    ) {
        self.type = type
        self.identifier = identifier
        self.label = label
        self.value = value
        self.index = index
    }
}

/// Where a finger is at t seconds from the start of its gesture, in the
/// command's coordinate space.
public struct TouchSample: Codable, Sendable {
    public var x: Double
    public var y: Double
    public var t: Double

    public init(x: Double, y: Double, t: Double) {
        self.x = x
        self.y = y
        self.t = t
    }
}
