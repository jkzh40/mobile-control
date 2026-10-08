import Foundation

/// An element to find, and how long to wait for it to exist.
public struct ElementQuery: Sendable, Equatable {
    public var selector: ElementSelector
    public var timeout: Double

    public init(_ selector: ElementSelector, timeout: Double = 5) {
        self.selector = selector
        self.timeout = timeout
    }
}

public struct Launch: Sendable, Equatable {
    public var bundleIdentifier: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(bundleIdentifier: String, arguments: [String] = [], environment: [String: String] = [:]) {
        self.bundleIdentifier = bundleIdentifier
        self.arguments = arguments
        self.environment = environment
    }
}

/// A one-finger drag from start to end that lifts at velocity.
public struct Drag: Sendable, Equatable {
    public var start: Point
    public var end: Point
    public var space: CoordinateSpace
    public var pressSeconds: Double
    public var velocity: GestureVelocity
    public var holdSeconds: Double

    public init(
        from start: Point, to end: Point, space: CoordinateSpace = .points, pressSeconds: Double = 0.05,
        velocity: GestureVelocity = .fast, holdSeconds: Double = 0
    ) {
        self.start = start
        self.end = end
        self.space = space
        self.pressSeconds = pressSeconds
        self.velocity = velocity
        self.holdSeconds = holdSeconds
    }
}

/// Finger paths played as one synthesized event. Each finger's first sample
/// presses it down and its last lifts it. Fingers whose times overlap touch
/// together.
public struct Gesture: Sendable, Equatable {
    public var space: CoordinateSpace
    public var touches: [[TouchSample]]

    /// Throws when a finger has fewer than two samples, a time is negative or
    /// not finite, or a finger's times decrease. Pixels are not accepted.
    public init(space: CoordinateSpace = .points, touches: [[TouchSample]]) throws {
        guard space != .pixels else { throw CommandError("a gesture's coordinates are points or normalized") }
        guard !touches.isEmpty else { throw CommandError("a gesture needs at least one finger") }
        for finger in touches {
            guard finger.count >= 2 else { throw CommandError("a finger needs a press and a lift sample") }
            guard finger.allSatisfy({ $0.t >= 0 && $0.t.isFinite && $0.x.isFinite && $0.y.isFinite }) else {
                throw CommandError("a finger's samples need finite coordinates and times of 0 or more")
            }
            guard zip(finger, finger.dropFirst()).allSatisfy({ $0.t <= $1.t }) else {
                throw CommandError("a finger's times must not decrease")
            }
        }
        self.space = space
        self.touches = touches
    }

    /// Seconds from the first press to the last lift.
    public var seconds: Double { touches.compactMap { $0.last?.t }.max() ?? 0 }
}

/// One action the runner performs. In JSON, an object whose `action` names the
/// case and whose other keys are its fields.
public enum Command: Sendable, Equatable {
    case launch(Launch)
    case activate(bundleIdentifier: String)
    /// Acts on the app from now on, without changing its state.
    case target(bundleIdentifier: String)
    case terminate
    /// False stops XCTest waiting for the app to idle before and after each
    /// action, until a later idleWaits true.
    case idleWaits(enabled: Bool)
    case wait(ElementQuery)
    case waitGone(ElementQuery)
    case exists(ElementSelector)
    case tap(ElementQuery)
    case doubleTap(ElementQuery)
    case press(ElementQuery, seconds: Double)
    /// Types into the element after tapping it, or into the focused element
    /// when there is no query.
    case type(ElementQuery?, text: String)
    case key(KeyName)
    case swipe(SwipeDirection, on: ElementSelector?)
    case tapAt(Point, space: CoordinateSpace)
    /// Reports the elements at a point, from the accessibility tree.
    case elementAt(Point, space: CoordinateSpace)
    case drag(Drag)
    case gesture(Gesture)
    case pause(seconds: Double)
    case home
    case screenshot
    case describe
    case tree(maxDepth: Int?)
    case audit

    /// The JSON `action` of each case.
    public var action: String {
        switch self {
        case .launch: "launch"
        case .activate: "activate"
        case .target: "target"
        case .terminate: "terminate"
        case .idleWaits: "idleWaits"
        case .wait: "wait"
        case .waitGone: "waitGone"
        case .exists: "exists"
        case .tap: "tap"
        case .doubleTap: "doubleTap"
        case .press: "press"
        case .type: "type"
        case .key: "key"
        case .swipe: "swipe"
        case .tapAt: "tapAt"
        case .elementAt: "elementAt"
        case .drag: "drag"
        case .gesture: "gesture"
        case .pause: "pause"
        case .home: "home"
        case .screenshot: "screenshot"
        case .describe: "describe"
        case .tree: "tree"
        case .audit: "audit"
        }
    }
}

public struct CommandError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension Command: Codable {
    enum Key: String, CodingKey {
        case action, bundleIdentifier, arguments, environment, enabled, selector, timeout, seconds, text
        case key, direction, x, y, endX, endY, space, pressSeconds, velocity, holdSeconds, touches, maxDepth
    }

    // swiftlint:disable:next cyclomatic_complexity - one case per action
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let action = try c.decode(String.self, forKey: .action)
        func query() throws -> ElementQuery {
            ElementQuery(
                try c.decode(ElementSelector.self, forKey: .selector),
                timeout: try c.decodeIfPresent(Double.self, forKey: .timeout) ?? 5)
        }
        func point(_ x: Key, _ y: Key) throws -> Point {
            Point(x: try c.decode(Double.self, forKey: x), y: try c.decode(Double.self, forKey: y))
        }
        func seconds(_ key: Key, default value: Double? = nil) throws -> Double {
            let seconds =
                try value.map { try c.decodeIfPresent(Double.self, forKey: key) ?? $0 }
                ?? c.decode(Double.self, forKey: key)
            guard seconds >= 0, seconds.isFinite else {
                throw DecodingError.dataCorruptedError(
                    forKey: key, in: c, debugDescription: "\(key.rawValue) must be 0 or more")
            }
            return seconds
        }
        let space = try c.decodeIfPresent(CoordinateSpace.self, forKey: .space) ?? .points
        switch action {
        case "launch":
            self = .launch(
                Launch(
                    bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier),
                    arguments: try c.decodeIfPresent([String].self, forKey: .arguments) ?? [],
                    environment: try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]))
        case "activate": self = .activate(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier))
        case "target": self = .target(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier))
        case "terminate": self = .terminate
        case "idleWaits": self = .idleWaits(enabled: try c.decode(Bool.self, forKey: .enabled))
        case "wait": self = .wait(try query())
        case "waitGone": self = .waitGone(try query())
        case "exists": self = .exists(try c.decode(ElementSelector.self, forKey: .selector))
        case "tap": self = .tap(try query())
        case "doubleTap": self = .doubleTap(try query())
        case "press": self = .press(try query(), seconds: try seconds(.seconds, default: 1))
        case "type":
            self = .type(
                c.contains(.selector) ? try query() : nil, text: try c.decode(String.self, forKey: .text))
        case "key": self = .key(try c.decode(KeyName.self, forKey: .key))
        case "swipe":
            self = .swipe(
                try c.decode(SwipeDirection.self, forKey: .direction),
                on: try c.decodeIfPresent(ElementSelector.self, forKey: .selector))
        case "tapAt": self = .tapAt(try point(.x, .y), space: space)
        case "elementAt": self = .elementAt(try point(.x, .y), space: space)
        case "drag":
            self = .drag(
                Drag(
                    from: try point(.x, .y), to: try point(.endX, .endY), space: space,
                    pressSeconds: try seconds(.pressSeconds, default: 0.05),
                    velocity: try c.decodeIfPresent(GestureVelocity.self, forKey: .velocity) ?? .fast,
                    holdSeconds: try seconds(.holdSeconds, default: 0)))
        case "gesture":
            do {
                self = .gesture(
                    try Gesture(space: space, touches: try c.decode([[TouchSample]].self, forKey: .touches)))
            } catch let error as CommandError {
                throw DecodingError.dataCorruptedError(forKey: .touches, in: c, debugDescription: error.message)
            }
        case "pause": self = .pause(seconds: try seconds(.seconds))
        case "home": self = .home
        case "screenshot": self = .screenshot
        case "describe": self = .describe
        case "tree": self = .tree(maxDepth: try c.decodeIfPresent(Int.self, forKey: .maxDepth))
        case "audit": self = .audit
        default:
            throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "unknown action \(action)")
        }
    }

    // swiftlint:disable:next cyclomatic_complexity - one case per action
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(action, forKey: .action)
        func query(_ query: ElementQuery) throws {
            try c.encode(query.selector, forKey: .selector)
            try c.encode(query.timeout, forKey: .timeout)
        }
        switch self {
        case .launch(let launch):
            try c.encode(launch.bundleIdentifier, forKey: .bundleIdentifier)
            try c.encode(launch.arguments, forKey: .arguments)
            try c.encode(launch.environment, forKey: .environment)
        case .activate(let bundleIdentifier), .target(let bundleIdentifier):
            try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        case .idleWaits(let enabled): try c.encode(enabled, forKey: .enabled)
        case .wait(let q), .waitGone(let q), .tap(let q), .doubleTap(let q): try query(q)
        case .exists(let selector): try c.encode(selector, forKey: .selector)
        case .press(let q, let seconds):
            try query(q)
            try c.encode(seconds, forKey: .seconds)
        case .type(let q, let text):
            if let q { try query(q) }
            try c.encode(text, forKey: .text)
        case .key(let key): try c.encode(key, forKey: .key)
        case .swipe(let direction, let selector):
            try c.encode(direction, forKey: .direction)
            try c.encodeIfPresent(selector, forKey: .selector)
        case .tapAt(let point, let space), .elementAt(let point, let space):
            try c.encode(point.x, forKey: .x)
            try c.encode(point.y, forKey: .y)
            try c.encode(space, forKey: .space)
        case .drag(let drag):
            try c.encode(drag.start.x, forKey: .x)
            try c.encode(drag.start.y, forKey: .y)
            try c.encode(drag.end.x, forKey: .endX)
            try c.encode(drag.end.y, forKey: .endY)
            try c.encode(drag.space, forKey: .space)
            try c.encode(drag.pressSeconds, forKey: .pressSeconds)
            try c.encode(drag.velocity, forKey: .velocity)
            try c.encode(drag.holdSeconds, forKey: .holdSeconds)
        case .gesture(let gesture):
            try c.encode(gesture.space, forKey: .space)
            try c.encode(gesture.touches, forKey: .touches)
        case .pause(let seconds): try c.encode(seconds, forKey: .seconds)
        case .tree(let maxDepth): try c.encodeIfPresent(maxDepth, forKey: .maxDepth)
        case .terminate, .home, .screenshot, .describe, .audit: break
        }
    }
}
