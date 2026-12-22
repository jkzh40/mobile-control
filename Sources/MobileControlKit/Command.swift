import Foundation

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
    /// The Mac launches the app with devicectl or simctl, which write its
    /// standard output and standard error to the session's console file.
    /// The runner then waits for the process and activates it.
    public var console: Bool
    /// The simulator stand-ins whose libraries the app loads, by their
    /// folder's name in StandIns/. The Mac puts them into the environment.
    public var standIns: [String]

    public init(
        bundleIdentifier: String, arguments: [String] = [], environment: [String: String] = [:], console: Bool = false,
        standIns: [String] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.arguments = arguments
        self.environment = environment
        self.console = console
        self.standIns = standIns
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

/// What adjust sets an element to.
public enum Adjustment: Sendable, Equatable {
    /// The text of the row a picker wheel scrolls to.
    case value(String)
    /// A slider's position, from 0 to 1.
    case position(Double)
}

/// Finger paths played as one synthesized event. Each finger's first sample
/// presses it down and its last lifts it. Fingers whose times overlap touch
/// together.
public struct Gesture: Sendable, Equatable {
    public var space: CoordinateSpace
    public var touches: [[TouchSample]]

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

/// Another plan file, whose steps a plan plays in place of the call.
public struct PlanCall: Sendable, Equatable {
    public var path: String
    /// Values for the called plan's variables, which may name the caller's.
    public var variables: [String: String]

    public init(path: String, variables: [String: String] = [:]) {
        self.path = path
        self.variables = variables
    }
}

/// One action the runner performs. In JSON, an object whose `action` names the
/// case and whose other keys are its fields.
public enum Command: Sendable, Equatable {
    case launch(Launch)
    case activate(bundleIdentifier: String)
    /// Acts on the app from now on, without changing its state.
    case target(bundleIdentifier: String)
    /// Ends the app's process at once, without the app's lifecycle events.
    case terminate
    /// Swipes the app's cards away in the app switcher, as a person
    /// force-closes it. An app in front resigns active, enters the
    /// background and gets applicationWillTerminate. A suspended app gets no
    /// callbacks.
    case forceClose
    /// False stops XCTest waiting for the app to idle before and after each
    /// action, until a later idleWaits true.
    case idleWaits(enabled: Bool)
    case wait(ElementQuery)
    case waitGone(ElementQuery)
    case exists(ElementSelector)
    /// Fails unless the selector's element, or its count of matches, meets
    /// the expectation within the query's timeout.
    case assert(ElementQuery, ElementExpectation)
    /// Fails unless a snapshot within timeout matches the template.
    case assertTree(TreeTemplateSource, timeout: Double)
    case tap(ElementQuery)
    case doubleTap(ElementQuery)
    case press(ElementQuery, seconds: Double)
    /// Types into the element after tapping it, or into the focused element
    /// when there is no query. With clear, it first empties the field.
    case type(ElementQuery?, text: String, clear: Bool = false)
    case key(KeyName)
    /// Taps the software keyboard's hide key, and fails unless a snapshot
    /// then shows no keyboard. Without a keyboard it does nothing.
    case hideKeyboard
    /// Performs the element's accessibility custom action of this name, such
    /// as a row's Delete, and fails with the element's actions when it has
    /// none of that name.
    case accessibilityAction(ElementQuery, name: String)
    /// Scrolls a picker wheel to a value or moves a slider to a position,
    /// and fails unless the element then shows it.
    case adjust(ElementQuery, Adjustment)
    case swipe(SwipeDirection, on: ElementSelector?)
    /// Swipes the selector's within element, or the app, until the
    /// selector's element shows inside it, at most maxSwipes times.
    case scrollTo(ElementSelector, direction: SwipeDirection, maxSwipes: Int)
    case tapAt(Point, space: CoordinateSpace)
    /// Reports the elements at a point, from the accessibility tree.
    case elementAt(Point, space: CoordinateSpace)
    case drag(Drag)
    case gesture(Gesture)
    case pause(seconds: Double)
    /// Waits until the accessibility tree holds still for quietSeconds, and
    /// fails when it does not within timeout.
    case waitStable(quietSeconds: Double, timeout: Double)
    /// Rotates the device. The runner does it, on devices and simulators.
    case orientation(DeviceOrientation)
    /// Simulates the device's location until a later location command. The
    /// Mac does it, with devicectl, without the runner.
    case location(Coordinate)
    /// Simulates movement along a route, which goes on while later steps run.
    case locationRoute(LocationRoute)
    /// Returns the device to its real location.
    case clearLocation
    case install(path: String)
    case uninstall(bundleIdentifier: String)
    /// Uninstalls the app and installs it again, which clears its data and
    /// permissions: from path, or on a simulator without one, from the
    /// installed bundle.
    case resetApp(bundleIdentifier: String, path: String?)
    case button(DeviceButton)
    /// Taps the button with this label on the front alert, SpringBoard's or
    /// the app's, once one shows within timeout.
    case alert(button: String, timeout: Double)
    /// Changes an app's access to a privacy service, on a simulator, from
    /// the Mac.
    case permission(PermissionChange)
    /// Delivers a push notification to an app, on a simulator, from the Mac.
    case push(bundleIdentifier: String, PushPayload)
    /// Overrides what a simulator's status bar shows, or with nil clears the
    /// overrides, from the Mac.
    case statusBar(StatusBarOverride?)
    /// Sets a simulator's clipboard to the text, or with nil reads it, from
    /// the Mac.
    case clipboard(String?)
    /// Enrolls a simulator in Face ID or Touch ID, or answers its prompt, from
    /// the Mac.
    case biometric(BiometricEvent)
    /// Removes every item from a simulator's keychain, from the Mac.
    case resetKeychain
    /// Adds photos, videos and contacts to a simulator's library, from the
    /// Mac.
    case addMedia(paths: [String])
    /// Sets a simulator's preferred content size, which it keeps, from the
    /// Mac.
    case contentSize(ContentSize)
    /// Turns a simulator's Increase Contrast on or off, which it keeps, from
    /// the Mac.
    case increaseContrast(enabled: Bool)
    /// Turns CFNetwork's HAR recording in a simulator on or off, from the
    /// Mac. Only an app launched with the network stand-in is recorded.
    case networkRecording(enabled: Bool)
    /// The requests CFNetwork recorded since the recording was turned on, as
    /// a HAR file: the app's, or with nil every process's.
    case har(bundleIdentifier: String?)
    /// Moves the wall clock and time zone of simulator apps launched with
    /// the clock stand-in, from the Mac.
    case clock(ClockChange)
    /// Sets a simulator's Low Power Mode, thermal state and battery, or
    /// sends its apps a memory warning, from the Mac.
    case deviceState(DeviceStateChange)
    /// Opens a URL as the system does: a web page in Safari, a deep link in
    /// its app.
    case openURL(URL)
    /// Asks Siri, as if the text were spoken.
    case siri(text: String)
    case appearance(Appearance)
    /// Shows a system surface by its gesture, over whichever app is in front.
    case show(SystemSurface)
    case screenshot
    case describe
    /// With actions, each element also has the names of its accessibility
    /// custom actions, read one element at a time.
    case tree(maxDepth: Int?, actions: Bool = false)
    case audit
    /// Reads a screenshot with Apple Vision, on the Mac. overlay writes the
    /// screenshot with a box over each element.
    case see(ScreenReading, overlay: Bool)
    /// Finds text or a reference image on a screenshot, on the Mac.
    case find(ScreenSearch)
    /// Compares a region of a screenshot with a reference image, on the Mac.
    case compare(ScreenComparison)
    /// Compares the whole screenshot with a baseline image, on the Mac.
    case assertScreen(ScreenAssertion)
    /// Checks the screen for truncated text, overlapping controls and
    /// controls off the screen, from the tree and OCR on the Mac.
    case assertLayout(LayoutAssertion)
    /// Waits on the frames stream until the screen settles or shows text, on
    /// the Mac.
    case waitScreen(ScreenWait)
    /// Plays another plan's steps. The Mac replaces it with them before the
    /// run, so neither the runner nor the journal sees it.
    case runPlan(PlanCall)

    public var action: String {
        switch self {
        case .launch: "launch"
        case .activate: "activate"
        case .target: "target"
        case .terminate: "terminate"
        case .forceClose: "forceClose"
        case .idleWaits: "idleWaits"
        case .wait: "wait"
        case .waitGone: "waitGone"
        case .exists: "exists"
        case .assert: "assert"
        case .assertTree: "assertTree"
        case .tap: "tap"
        case .doubleTap: "doubleTap"
        case .press: "press"
        case .type: "type"
        case .key: "key"
        case .hideKeyboard: "hideKeyboard"
        case .accessibilityAction: "accessibilityAction"
        case .adjust: "adjust"
        case .swipe: "swipe"
        case .scrollTo: "scrollTo"
        case .tapAt: "tapAt"
        case .elementAt: "elementAt"
        case .drag: "drag"
        case .gesture: "gesture"
        case .pause: "pause"
        case .waitStable: "waitStable"
        case .orientation: "orientation"
        case .location: "location"
        case .locationRoute: "locationRoute"
        case .clearLocation: "clearLocation"
        case .install: "install"
        case .uninstall: "uninstall"
        case .resetApp: "resetApp"
        case .button: "button"
        case .alert: "alert"
        case .permission: "permission"
        case .push: "push"
        case .statusBar: "statusBar"
        case .clipboard: "clipboard"
        case .biometric: "biometric"
        case .resetKeychain: "keychain"
        case .addMedia: "addMedia"
        case .contentSize: "contentSize"
        case .increaseContrast: "increaseContrast"
        case .networkRecording: "networkRecording"
        case .har: "har"
        case .clock: "clock"
        case .deviceState: "deviceState"
        case .openURL: "openURL"
        case .siri: "siri"
        case .appearance: "appearance"
        case .show: "show"
        case .screenshot: "screenshot"
        case .describe: "describe"
        case .tree: "tree"
        case .audit: "audit"
        case .see: "see"
        case .find: "find"
        case .compare: "compare"
        case .assertScreen: "assertScreen"
        case .assertLayout: "assertLayout"
        case .waitScreen: "waitScreen"
        case .runPlan: "runPlan"
        }
    }

    /// Whether the Mac performs the command instead of the runner: a step on
    /// a screen selector finds its target on the Mac.
    public var runsOnHost: Bool {
        switch self {
        case .location, .locationRoute, .clearLocation, .install, .uninstall, .resetApp, .permission, .push,
            .statusBar, .clipboard, .biometric, .resetKeychain, .addMedia, .contentSize, .increaseContrast,
            .networkRecording, .har, .clock, .deviceState, .see, .find, .compare, .assertScreen, .assertLayout,
            .waitScreen, .runPlan:
            true
        default: selector?.screen != nil
        }
    }

    /// Throws when the command's selector finds text or an image, and the
    /// command acts on no such target.
    public func checkScreenSelector() throws {
        switch self {
        case .tap, .doubleTap, .press, .wait, .waitGone, .exists: return
        default:
            if selector?.screen != nil {
                throw CommandError(
                    "\(.text) or \(.image) selects for tap, doubleTap, press, wait, waitGone and exists")
            }
        }
    }

    /// Whether the command needs a session: all but those the Mac performs
    /// on the device itself, with devicectl or simctl.
    public var needsSession: Bool {
        switch self {
        case .location, .locationRoute, .clearLocation, .install, .uninstall, .resetApp, .permission, .push,
            .statusBar, .clipboard, .biometric, .resetKeychain, .addMedia, .contentSize, .increaseContrast,
            .networkRecording, .har, .clock, .deviceState:
            false
        default: true
        }
    }

    /// Whether the command acts inside the app's screen, so that a change of
    /// pixels that its changes do not explain is worth reporting. A command
    /// that switches apps or turns the screen changes every pixel.
    public var comparesPixels: Bool {
        switch self {
        case .tap, .doubleTap, .press, .type, .key, .hideKeyboard, .accessibilityAction, .adjust, .swipe, .scrollTo,
            .tapAt, .drag, .gesture, .alert:
            true
        default: false
        }
    }

    /// Whether the command acts on the app, so that what it changed on the
    /// screen is worth reporting.
    public var changesScreen: Bool {
        switch self {
        case .launch, .activate, .terminate, .forceClose, .tap, .doubleTap, .press, .type, .key, .hideKeyboard,
            .accessibilityAction,
            .adjust, .swipe, .scrollTo, .tapAt, .drag, .gesture, .orientation, .button, .alert, .openURL, .siri,
            .appearance,
            .show:
            true
        case .target, .idleWaits, .wait, .waitGone, .exists, .assert, .assertTree, .elementAt, .pause, .waitStable,
            .location,
            .locationRoute, .clearLocation, .install, .uninstall, .resetApp, .permission, .push, .statusBar,
            .clipboard, .biometric, .resetKeychain, .addMedia, .contentSize, .increaseContrast, .networkRecording,
            .har, .clock, .deviceState, .screenshot, .describe, .tree,
            .audit,
            .see, .find, .compare, .assertScreen, .assertLayout, .waitScreen, .runPlan:
            false
        }
    }
}

/// A broken rule of a command's fields. The message names selector fields
/// as a plan writes them. A caller with other names for the fields, such as
/// the CLI's flags, renders it with message(naming:).
public struct CommandError: LocalizedError, Equatable {
    public enum Part: Equatable, Sendable {
        case text(String)
        case field(ElementSelector.CodingKeys)
    }

    public struct Message: ExpressibleByStringInterpolation, Equatable, Sendable {
        public struct StringInterpolation: StringInterpolationProtocol {
            var parts: [Part] = []
            public init(literalCapacity: Int, interpolationCount: Int) {}
            public mutating func appendLiteral(_ literal: String) { parts.append(.text(literal)) }
            public mutating func appendInterpolation(_ field: ElementSelector.CodingKeys) {
                parts.append(.field(field))
            }
            /// The fields as a list whose last two join with conjunction:
            /// `a, b and c`.
            public mutating func appendInterpolation(
                list fields: [ElementSelector.CodingKeys], _ conjunction: String
            ) {
                for (position, field) in fields.enumerated() {
                    if position > 0 { parts.append(.text(position == fields.count - 1 ? " \(conjunction) " : ", ")) }
                    parts.append(.field(field))
                }
            }
            public mutating func appendInterpolation(_ value: some Any) {
                parts.append(.text(String(describing: value)))
            }
        }

        let parts: [Part]
        public init(stringLiteral value: String) { parts = [.text(value)] }
        public init(stringInterpolation: StringInterpolation) { parts = stringInterpolation.parts }
    }

    let parts: [Part]
    public init(_ message: Message) { parts = message.parts }

    public var message: String { message(naming: \.rawValue) }
    public var errorDescription: String? { message }

    public func message(naming name: (ElementSelector.CodingKeys) -> String) -> String {
        parts.map { part in
            switch part {
            case .text(let text): text
            case .field(let field): name(field)
            }
        }.joined()
    }
}

extension Command: Codable {
    enum Key: String, CodingKey {
        case action, bundleIdentifier, arguments, environment, enabled, selector, timeout, seconds, text
        case key, direction, x, y, endX, endY, space, pressSeconds, velocity, holdSeconds, touches, maxDepth
        case quiet, orientation, latitude, longitude, waypoints, speed, interval, distance
        case button, url, appearance, surface
        case fast, languages, minimumTextHeight, controls, icons, objects, barcodes, overlay
        case reference, region, limit, minimumScore, minimumTemplateScore, scaleMin, scaleMax, gone, longest
        case exists, count, value, label, valueContains, labelContains, selected, hittable
        case path, variables, maxSwipes, service, access, payload, clear, event, console, name, actions, position
        case standIns
        case time, batteryLevel, batteryState, wifiBars, cellularBars, operatorName, template
        case mask, maximumDifference, reset, paths, size, ignore
        case zone, now, shift, rate
        case lowPowerMode, thermalState, memoryWarning
    }

    static let readingFields = Set(ScreenReading.CodingKeys.allCases.map { Key(rawValue: $0.rawValue)! })

    /// The keys each action reads besides `action`. A step's object holds
    /// these and no others.
    static let fields: [String: Set<Key>] = [
        "launch": [.bundleIdentifier, .arguments, .environment, .console, .standIns], "activate": [.bundleIdentifier],
        "target": [.bundleIdentifier], "terminate": [], "forceClose": [], "idleWaits": [.enabled],
        "wait": [.selector, .timeout],
        "waitGone": [.selector, .timeout], "exists": [.selector],
        "assert": [
            .selector, .timeout, .exists, .count, .value, .label, .valueContains, .labelContains, .enabled, .selected,
            .hittable,
        ],
        "assertTree": [.template, .path, .timeout],
        "tap": [.selector, .timeout],
        "doubleTap": [.selector, .timeout], "press": [.selector, .timeout, .seconds],
        "type": [.selector, .timeout, .text, .clear], "key": [.key], "hideKeyboard": [],
        "accessibilityAction": [.selector, .timeout, .name],
        "adjust": [.selector, .timeout, .value, .position],
        "swipe": [.direction, .selector],
        "scrollTo": [.selector, .direction, .maxSwipes],
        "tapAt": [.x, .y, .space], "elementAt": [.x, .y, .space],
        "drag": [.x, .y, .endX, .endY, .space, .pressSeconds, .velocity, .holdSeconds],
        "gesture": [.touches, .space], "pause": [.seconds], "waitStable": [.quiet, .timeout],
        "orientation": [.orientation], "location": [.latitude, .longitude],
        "locationRoute": [.waypoints, .speed, .interval, .distance], "clearLocation": [], "install": [.path],
        "uninstall": [.bundleIdentifier], "resetApp": [.bundleIdentifier, .path], "button": [.button],
        "alert": [.button, .timeout], "permission": [.service, .access, .bundleIdentifier],
        "push": [.bundleIdentifier, .payload, .path],
        "statusBar": [.clear, .time, .batteryLevel, .batteryState, .wifiBars, .cellularBars, .operatorName],
        "clipboard": [.text], "biometric": [.event],
        "keychain": [.reset], "addMedia": [.paths], "contentSize": [.size], "increaseContrast": [.enabled],
        "networkRecording": [.enabled], "har": [.bundleIdentifier],
        "clock": [.bundleIdentifier, .reset, .zone, .now, .shift, .rate],
        "deviceState": [.reset, .lowPowerMode, .thermalState, .batteryLevel, .batteryState, .memoryWarning],
        "openURL": [.url], "siri": [.text], "appearance": [.appearance], "show": [.surface], "screenshot": [],
        "describe": [], "tree": [.maxDepth, .actions], "audit": [], "see": readingFields.union([.overlay]),
        "find": readingFields.union([
            .text, .reference, .region, .space, .limit, .minimumScore, .minimumTemplateScore, .scaleMin, .scaleMax,
            .overlay,
        ]),
        "compare": [.reference, .region, .space, .minimumScore, .overlay],
        "assertScreen": [.path, .mask, .space, .maximumDifference, .timeout],
        "assertLayout": [.ignore, .fast, .languages, .minimumTextHeight, .overlay],
        "waitScreen": readingFields.union([.text, .gone, .minimumScore, .quiet, .longest, .timeout]),
        "runPlan": [.path, .variables],
    ]

    public static var actions: Set<String> { Set(fields.keys) }

    public static func fieldNames(of action: String) -> Set<String>? { fields[action].map { Set($0.map(\.rawValue)) } }

    public init(from decoder: any Decoder) throws { try self.init(from: decoder, alongside: []) }

    /// Decodes the command from an object that may also hold the keys in
    /// alongside, such as a step's id.
    init(from decoder: any Decoder, alongside: Set<String>) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let action = try c.decode(String.self, forKey: .action)
        guard let fields = Self.fields[action] else {
            throw DecodingError.dataCorruptedError(
                forKey: .action, in: c,
                debugDescription:
                    "unknown action \(action): the actions are \(Self.actions.sorted().joined(separator: ", "))")
        }
        try decoder.rejectUnknownKeys(Set(fields.map(\.rawValue) + [Key.action.rawValue]).union(alongside), in: action)
        func query(timeout: Double = 5) throws -> ElementQuery {
            ElementQuery(
                try c.decode(ElementSelector.self, forKey: .selector), timeout: try seconds(.timeout, default: timeout))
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
        func optional<T: Decodable>(_ key: Key, _ value: inout T) throws {
            if let decoded = try c.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        func reading() throws -> ScreenReading { try ScreenReading(from: decoder) }
        func validated<T>(_ value: T, _ validate: (T) -> () throws -> Void) throws -> T {
            do {
                try validate(value)()
            } catch let error as CommandError {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: error.message))
            }
            return value
        }
        let space = try c.decodeIfPresent(CoordinateSpace.self, forKey: .space) ?? .points
        switch action {
        case "launch":
            self = .launch(
                Launch(
                    bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier),
                    arguments: try c.decodeIfPresent([String].self, forKey: .arguments) ?? [],
                    environment: try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:],
                    console: try c.decodeIfPresent(Bool.self, forKey: .console) ?? false,
                    standIns: try c.decodeIfPresent([String].self, forKey: .standIns) ?? []))
        case "activate": self = .activate(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier))
        case "target": self = .target(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier))
        case "terminate": self = .terminate
        case "forceClose": self = .forceClose
        case "idleWaits": self = .idleWaits(enabled: try c.decode(Bool.self, forKey: .enabled))
        case "wait": self = .wait(try query())
        case "waitGone": self = .waitGone(try query())
        case "exists": self = .exists(try c.decode(ElementSelector.self, forKey: .selector))
        case "assert":
            let query = try query(timeout: 0)
            let expectation = ElementExpectation(
                exists: try c.decodeIfPresent(Bool.self, forKey: .exists),
                count: try c.decodeIfPresent(Int.self, forKey: .count),
                value: try c.decodeIfPresent(String.self, forKey: .value),
                label: try c.decodeIfPresent(String.self, forKey: .label),
                valueContains: try c.decodeIfPresent(String.self, forKey: .valueContains),
                labelContains: try c.decodeIfPresent(String.self, forKey: .labelContains),
                enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled),
                selected: try c.decodeIfPresent(Bool.self, forKey: .selected),
                hittable: try c.decodeIfPresent(Bool.self, forKey: .hittable))
            self = .assert(
                query, try validated(expectation) { expectation in { try expectation.validate(for: query.selector) } })
        case "assertTree":
            let text = try c.decodeIfPresent(String.self, forKey: .template)
            let path = try c.decodeIfPresent(String.self, forKey: .path)
            let source: TreeTemplateSource
            switch (text, path) {
            case (let text?, nil):
                do {
                    source = .template(try TreeTemplate(text))
                } catch let error as CommandError {
                    throw DecodingError.dataCorruptedError(
                        forKey: .template, in: c, debugDescription: error.message)
                }
            case (nil, let path?): source = .path(path)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .template, in: c, debugDescription: "assertTree needs a template or a path, not both")
            }
            self = .assertTree(source, timeout: try seconds(.timeout, default: 0))
        case "tap": self = .tap(try query())
        case "doubleTap": self = .doubleTap(try query())
        case "press": self = .press(try query(), seconds: try seconds(.seconds, default: 1))
        case "type":
            if !c.contains(.selector), c.contains(.timeout) {
                throw DecodingError.dataCorruptedError(
                    forKey: .timeout, in: c, debugDescription: "a type step without a selector has no timeout")
            }
            let clear = try c.decodeIfPresent(Bool.self, forKey: .clear) ?? false
            self = .type(
                c.contains(.selector) ? try query() : nil,
                text: clear
                    ? try c.decodeIfPresent(String.self, forKey: .text) ?? ""
                    : try c.decode(String.self, forKey: .text),
                clear: clear)
        case "key": self = .key(try c.decode(KeyName.self, forKey: .key))
        case "hideKeyboard": self = .hideKeyboard
        case "accessibilityAction":
            self = .accessibilityAction(try query(), name: try c.decode(String.self, forKey: .name))
        case "adjust":
            let value = try c.decodeIfPresent(String.self, forKey: .value)
            let position = try c.decodeIfPresent(Double.self, forKey: .position)
            switch (value, position) {
            case (let value?, nil): self = .adjust(try query(), .value(value))
            case (nil, let position?):
                guard (0...1).contains(position) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .position, in: c, debugDescription: "position must be from 0 to 1")
                }
                self = .adjust(try query(), .position(position))
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .value, in: c,
                    debugDescription: "adjust takes value, for a picker wheel, or position, for a slider")
            }
        case "swipe":
            self = .swipe(
                try c.decode(SwipeDirection.self, forKey: .direction),
                on: try c.decodeIfPresent(ElementSelector.self, forKey: .selector))
        case "scrollTo":
            let maxSwipes = try c.decodeIfPresent(Int.self, forKey: .maxSwipes) ?? 10
            guard maxSwipes >= 1 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .maxSwipes, in: c, debugDescription: "maxSwipes must be 1 or more")
            }
            self = .scrollTo(
                try c.decode(ElementSelector.self, forKey: .selector),
                direction: try c.decodeIfPresent(SwipeDirection.self, forKey: .direction) ?? .up, maxSwipes: maxSwipes)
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
        case "waitStable":
            self = .waitStable(
                quietSeconds: try seconds(.quiet, default: 0.3), timeout: try seconds(.timeout, default: 5))
        case "orientation": self = .orientation(try c.decode(DeviceOrientation.self, forKey: .orientation))
        case "location": self = .location(try Coordinate(from: decoder))
        case "locationRoute":
            if c.contains(.distance), c.contains(.interval) {
                throw DecodingError.dataCorruptedError(
                    forKey: .distance, in: c, debugDescription: "a route updates by interval or by distance, not both")
            }
            let updates: LocationRoute.Updates =
                try c.decodeIfPresent(Double.self, forKey: .distance).map { .distance($0) }
                ?? .interval(try c.decodeIfPresent(Double.self, forKey: .interval) ?? 1)
            do {
                self = .locationRoute(
                    try LocationRoute(
                        waypoints: try c.decode([Coordinate].self, forKey: .waypoints),
                        speed: try c.decode(Double.self, forKey: .speed), updates: updates))
            } catch let error as CommandError {
                throw DecodingError.dataCorruptedError(forKey: .waypoints, in: c, debugDescription: error.message)
            }
        case "clearLocation": self = .clearLocation
        case "install": self = .install(path: try c.decode(String.self, forKey: .path))
        case "uninstall": self = .uninstall(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier))
        case "resetApp":
            self = .resetApp(
                bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier),
                path: try c.decodeIfPresent(String.self, forKey: .path))
        case "button": self = .button(try c.decode(DeviceButton.self, forKey: .button))
        case "alert":
            self = .alert(
                button: try c.decode(String.self, forKey: .button), timeout: try seconds(.timeout, default: 5))
        case "permission":
            do {
                self = .permission(
                    try PermissionChange(
                        service: try c.decode(PrivacyService.self, forKey: .service),
                        access: try c.decode(PermissionChange.Access.self, forKey: .access),
                        bundleIdentifier: try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)))
            } catch let error as CommandError {
                throw DecodingError.dataCorruptedError(
                    forKey: .bundleIdentifier, in: c, debugDescription: error.message)
            }
        case "push":
            let payload = try c.decodeIfPresent([String: JSONValue].self, forKey: .payload)
            let path = try c.decodeIfPresent(String.self, forKey: .path)
            let push: PushPayload
            switch (payload, path) {
            case (let payload?, nil): push = .payload(payload)
            case (nil, let path?): push = .path(path)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .payload, in: c, debugDescription: "push needs a payload or a path, not both")
            }
            self = .push(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier), push)
        case "statusBar":
            let override = StatusBarOverride(
                time: try c.decodeIfPresent(String.self, forKey: .time),
                batteryLevel: try c.decodeIfPresent(Int.self, forKey: .batteryLevel),
                batteryState: try c.decodeIfPresent(StatusBarOverride.BatteryState.self, forKey: .batteryState),
                wifiBars: try c.decodeIfPresent(Int.self, forKey: .wifiBars),
                cellularBars: try c.decodeIfPresent(Int.self, forKey: .cellularBars),
                operatorName: try c.decodeIfPresent(String.self, forKey: .operatorName))
            if try c.decodeIfPresent(Bool.self, forKey: .clear) == true {
                guard override == StatusBarOverride() else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .clear, in: c, debugDescription: "clear excludes the other fields")
                }
                self = .statusBar(nil)
            } else {
                self = .statusBar(try validated(override, StatusBarOverride.validate))
            }
        case "clipboard": self = .clipboard(try c.decodeIfPresent(String.self, forKey: .text))
        case "biometric": self = .biometric(try c.decode(BiometricEvent.self, forKey: .event))
        case "keychain":
            guard try c.decode(Bool.self, forKey: .reset) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .reset, in: c, debugDescription: "keychain takes reset: true")
            }
            self = .resetKeychain
        case "addMedia":
            let paths = try c.decode([String].self, forKey: .paths)
            guard !paths.isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .paths, in: c, debugDescription: "addMedia needs at least one path")
            }
            self = .addMedia(paths: paths)
        case "contentSize": self = .contentSize(try c.decode(ContentSize.self, forKey: .size))
        case "increaseContrast": self = .increaseContrast(enabled: try c.decode(Bool.self, forKey: .enabled))
        case "networkRecording": self = .networkRecording(enabled: try c.decode(Bool.self, forKey: .enabled))
        case "har": self = .har(bundleIdentifier: try c.decodeIfPresent(String.self, forKey: .bundleIdentifier))
        case "clock":
            let change = ClockChange(
                bundleIdentifier: try c.decodeIfPresent(String.self, forKey: .bundleIdentifier),
                reset: try c.decodeIfPresent(Bool.self, forKey: .reset) ?? false,
                zone: try c.decodeIfPresent(String.self, forKey: .zone),
                now: try c.decodeIfPresent(String.self, forKey: .now),
                shift: try c.decodeIfPresent(String.self, forKey: .shift),
                rate: try c.decodeIfPresent(Double.self, forKey: .rate))
            self = .clock(try validated(change, ClockChange.validate))
        case "deviceState":
            let change = DeviceStateChange(
                reset: try c.decodeIfPresent(Bool.self, forKey: .reset) ?? false,
                lowPowerMode: try c.decodeIfPresent(Bool.self, forKey: .lowPowerMode),
                thermalState: try c.decodeIfPresent(DeviceStateChange.ThermalState.self, forKey: .thermalState),
                batteryLevel: try c.decodeIfPresent(Int.self, forKey: .batteryLevel),
                batteryState: try c.decodeIfPresent(StatusBarOverride.BatteryState.self, forKey: .batteryState),
                memoryWarning: try c.decodeIfPresent(Bool.self, forKey: .memoryWarning) ?? false)
            self = .deviceState(try validated(change, DeviceStateChange.validate))
        case "openURL":
            let text = try c.decode(String.self, forKey: .url)
            guard let url = URL(string: text), let scheme = url.scheme, !scheme.isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .url, in: c, debugDescription: "\(text) is not a URL with a scheme")
            }
            self = .openURL(url)
        case "siri": self = .siri(text: try c.decode(String.self, forKey: .text))
        case "appearance": self = .appearance(try c.decode(Appearance.self, forKey: .appearance))
        case "show": self = .show(try c.decode(SystemSurface.self, forKey: .surface))
        case "screenshot": self = .screenshot
        case "describe": self = .describe
        case "tree":
            self = .tree(
                maxDepth: try c.decodeIfPresent(Int.self, forKey: .maxDepth),
                actions: try c.decodeIfPresent(Bool.self, forKey: .actions) ?? false)
        case "audit": self = .audit
        case "see":
            self = .see(
                try validated(try reading(), ScreenReading.validate),
                overlay: try c.decodeIfPresent(Bool.self, forKey: .overlay) ?? false)
        case "find":
            var search = ScreenSearch(
                text: try c.decodeIfPresent(String.self, forKey: .text),
                reference: try c.decodeIfPresent(String.self, forKey: .reference))
            search.region = try c.decodeIfPresent(Frame.self, forKey: .region)
            search.space = space
            try optional(.limit, &search.limit)
            try optional(.minimumScore, &search.minimumScore)
            try optional(.minimumTemplateScore, &search.minimumTemplateScore)
            try optional(.scaleMin, &search.scaleMin)
            try optional(.scaleMax, &search.scaleMax)
            try optional(.overlay, &search.overlay)
            search.reading = try reading()
            self = .find(try validated(search, ScreenSearch.validate))
        case "compare":
            var comparison = ScreenComparison(
                reference: try c.decode(String.self, forKey: .reference),
                region: try c.decode(Frame.self, forKey: .region))
            comparison.space = space
            try optional(.minimumScore, &comparison.minimumScore)
            try optional(.overlay, &comparison.overlay)
            self = .compare(try validated(comparison, ScreenComparison.validate))
        case "assertScreen":
            var assertion = ScreenAssertion(path: try c.decode(String.self, forKey: .path))
            try optional(.mask, &assertion.mask)
            assertion.space = space
            try optional(.maximumDifference, &assertion.maximumDifference)
            assertion.timeout = try seconds(.timeout, default: 0)
            self = .assertScreen(try validated(assertion, ScreenAssertion.validate))
        case "assertLayout":
            var assertion = LayoutAssertion()
            try optional(.ignore, &assertion.ignore)
            try optional(.overlay, &assertion.overlay)
            assertion.reading = try reading()
            self = .assertLayout(try validated(assertion, LayoutAssertion.validate))
        case "waitScreen":
            var wait = ScreenWait(text: try c.decodeIfPresent(String.self, forKey: .text))
            try optional(.gone, &wait.gone)
            try optional(.minimumScore, &wait.minimumScore)
            try optional(.quiet, &wait.quiet)
            try optional(.longest, &wait.longest)
            try optional(.timeout, &wait.timeout)
            wait.reading = try reading()
            self = .waitScreen(try validated(wait, ScreenWait.validate))
        case "runPlan":
            self = .runPlan(
                PlanCall(
                    path: try c.decode(String.self, forKey: .path),
                    variables: try c.decodeIfPresent([String: String].self, forKey: .variables) ?? [:]))
        default: preconditionFailure("Command.fields lists \(action), which has no case")
        }
        do {
            try checkScreenSelector()
        } catch let error as CommandError {
            throw DecodingError.dataCorruptedError(forKey: .selector, in: c, debugDescription: error.message)
        }
    }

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
            if launch.console { try c.encode(true, forKey: .console) }
            if !launch.standIns.isEmpty { try c.encode(launch.standIns, forKey: .standIns) }
        case .activate(let bundleIdentifier), .target(let bundleIdentifier), .uninstall(let bundleIdentifier):
            try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
        case .install(let path): try c.encode(path, forKey: .path)
        case .resetApp(let bundleIdentifier, let path):
            try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
            try c.encodeIfPresent(path, forKey: .path)
        case .idleWaits(let enabled), .increaseContrast(let enabled), .networkRecording(let enabled):
            try c.encode(enabled, forKey: .enabled)
        case .har(let bundleIdentifier): try c.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        case .clock(let change):
            try c.encodeIfPresent(change.bundleIdentifier, forKey: .bundleIdentifier)
            if change.reset { try c.encode(true, forKey: .reset) }
            try c.encodeIfPresent(change.zone, forKey: .zone)
            try c.encodeIfPresent(change.now, forKey: .now)
            try c.encodeIfPresent(change.shift, forKey: .shift)
            try c.encodeIfPresent(change.rate, forKey: .rate)
        case .deviceState(let change):
            if change.reset { try c.encode(true, forKey: .reset) }
            try c.encodeIfPresent(change.lowPowerMode, forKey: .lowPowerMode)
            try c.encodeIfPresent(change.thermalState, forKey: .thermalState)
            try c.encodeIfPresent(change.batteryLevel, forKey: .batteryLevel)
            try c.encodeIfPresent(change.batteryState, forKey: .batteryState)
            if change.memoryWarning { try c.encode(true, forKey: .memoryWarning) }
        case .wait(let q), .waitGone(let q), .tap(let q), .doubleTap(let q): try query(q)
        case .exists(let selector): try c.encode(selector, forKey: .selector)
        case .assert(let q, let expectation):
            try query(q)
            try c.encodeIfPresent(expectation.exists, forKey: .exists)
            try c.encodeIfPresent(expectation.count, forKey: .count)
            try c.encodeIfPresent(expectation.value, forKey: .value)
            try c.encodeIfPresent(expectation.label, forKey: .label)
            try c.encodeIfPresent(expectation.valueContains, forKey: .valueContains)
            try c.encodeIfPresent(expectation.labelContains, forKey: .labelContains)
            try c.encodeIfPresent(expectation.enabled, forKey: .enabled)
            try c.encodeIfPresent(expectation.selected, forKey: .selected)
            try c.encodeIfPresent(expectation.hittable, forKey: .hittable)
        case .assertTree(let source, let timeout):
            switch source {
            case .template(let template): try c.encode(template.text, forKey: .template)
            case .path(let path): try c.encode(path, forKey: .path)
            }
            try c.encode(timeout, forKey: .timeout)
        case .press(let q, let seconds):
            try query(q)
            try c.encode(seconds, forKey: .seconds)
        case .type(let q, let text, let clear):
            if let q { try query(q) }
            try c.encode(text, forKey: .text)
            if clear { try c.encode(true, forKey: .clear) }
        case .key(let key): try c.encode(key, forKey: .key)
        case .accessibilityAction(let q, let name):
            try query(q)
            try c.encode(name, forKey: .name)
        case .adjust(let q, .value(let value)):
            try query(q)
            try c.encode(value, forKey: .value)
        case .adjust(let q, .position(let position)):
            try query(q)
            try c.encode(position, forKey: .position)
        case .swipe(let direction, let selector):
            try c.encode(direction, forKey: .direction)
            try c.encodeIfPresent(selector, forKey: .selector)
        case .scrollTo(let selector, let direction, let maxSwipes):
            try c.encode(selector, forKey: .selector)
            try c.encode(direction, forKey: .direction)
            try c.encode(maxSwipes, forKey: .maxSwipes)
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
        case .waitStable(let quiet, let timeout):
            try c.encode(quiet, forKey: .quiet)
            try c.encode(timeout, forKey: .timeout)
        case .orientation(let orientation): try c.encode(orientation, forKey: .orientation)
        case .location(let coordinate):
            try c.encode(coordinate.latitude, forKey: .latitude)
            try c.encode(coordinate.longitude, forKey: .longitude)
        case .locationRoute(let route):
            try c.encode(route.waypoints, forKey: .waypoints)
            try c.encode(route.speed, forKey: .speed)
            switch route.updates {
            case .interval(let seconds): try c.encode(seconds, forKey: .interval)
            case .distance(let meters): try c.encode(meters, forKey: .distance)
            }
        case .tree(let maxDepth, let actions):
            try c.encodeIfPresent(maxDepth, forKey: .maxDepth)
            if actions { try c.encode(true, forKey: .actions) }
        case .button(let button): try c.encode(button, forKey: .button)
        case .alert(let button, let timeout):
            try c.encode(button, forKey: .button)
            try c.encode(timeout, forKey: .timeout)
        case .permission(let change):
            try c.encode(change.service, forKey: .service)
            try c.encode(change.access, forKey: .access)
            try c.encodeIfPresent(change.bundleIdentifier, forKey: .bundleIdentifier)
        case .push(let bundleIdentifier, let push):
            try c.encode(bundleIdentifier, forKey: .bundleIdentifier)
            switch push {
            case .payload(let payload): try c.encode(payload, forKey: .payload)
            case .path(let path): try c.encode(path, forKey: .path)
            }
        case .statusBar(nil): try c.encode(true, forKey: .clear)
        case .statusBar(let override?):
            try c.encodeIfPresent(override.time, forKey: .time)
            try c.encodeIfPresent(override.batteryLevel, forKey: .batteryLevel)
            try c.encodeIfPresent(override.batteryState, forKey: .batteryState)
            try c.encodeIfPresent(override.wifiBars, forKey: .wifiBars)
            try c.encodeIfPresent(override.cellularBars, forKey: .cellularBars)
            try c.encodeIfPresent(override.operatorName, forKey: .operatorName)
        case .clipboard(let text): try c.encodeIfPresent(text, forKey: .text)
        case .biometric(let event): try c.encode(event, forKey: .event)
        case .resetKeychain: try c.encode(true, forKey: .reset)
        case .addMedia(let paths): try c.encode(paths, forKey: .paths)
        case .contentSize(let size): try c.encode(size, forKey: .size)
        case .openURL(let url): try c.encode(url.absoluteString, forKey: .url)
        case .siri(let text): try c.encode(text, forKey: .text)
        case .appearance(let appearance): try c.encode(appearance, forKey: .appearance)
        case .show(let surface): try c.encode(surface, forKey: .surface)
        case .see(let reading, let overlay):
            try encode(reading)
            try c.encode(overlay, forKey: .overlay)
        case .find(let search):
            try c.encodeIfPresent(search.text, forKey: .text)
            try c.encodeIfPresent(search.reference, forKey: .reference)
            try c.encodeIfPresent(search.region, forKey: .region)
            try c.encode(search.space, forKey: .space)
            try c.encode(search.limit, forKey: .limit)
            try c.encode(search.minimumScore, forKey: .minimumScore)
            try c.encode(search.minimumTemplateScore, forKey: .minimumTemplateScore)
            try c.encode(search.scaleMin, forKey: .scaleMin)
            try c.encode(search.scaleMax, forKey: .scaleMax)
            try c.encode(search.overlay, forKey: .overlay)
            try encode(search.reading)
        case .compare(let comparison):
            try c.encode(comparison.reference, forKey: .reference)
            try c.encode(comparison.region, forKey: .region)
            try c.encode(comparison.space, forKey: .space)
            try c.encode(comparison.minimumScore, forKey: .minimumScore)
            try c.encode(comparison.overlay, forKey: .overlay)
        case .assertScreen(let assertion):
            try c.encode(assertion.path, forKey: .path)
            try c.encode(assertion.mask, forKey: .mask)
            try c.encode(assertion.space, forKey: .space)
            try c.encode(assertion.maximumDifference, forKey: .maximumDifference)
            try c.encode(assertion.timeout, forKey: .timeout)
        case .assertLayout(let assertion):
            if !assertion.ignore.isEmpty { try c.encode(assertion.ignore, forKey: .ignore) }
            try c.encode(assertion.overlay, forKey: .overlay)
            try c.encode(assertion.reading.fast, forKey: .fast)
            try c.encode(assertion.reading.languages, forKey: .languages)
            try c.encode(assertion.reading.minimumTextHeight, forKey: .minimumTextHeight)
        case .waitScreen(let wait):
            try c.encodeIfPresent(wait.text, forKey: .text)
            try c.encode(wait.gone, forKey: .gone)
            try c.encode(wait.minimumScore, forKey: .minimumScore)
            try c.encode(wait.quiet, forKey: .quiet)
            try c.encode(wait.longest, forKey: .longest)
            try c.encode(wait.timeout, forKey: .timeout)
            try encode(wait.reading)
        case .runPlan(let call):
            try c.encode(call.path, forKey: .path)
            try c.encode(call.variables, forKey: .variables)
        case .terminate, .forceClose, .hideKeyboard, .screenshot, .describe, .audit, .clearLocation: break
        }
        func encode(_ reading: ScreenReading) throws { try reading.encode(to: encoder) }
    }
}

extension Command {
    public var selector: ElementSelector? {
        switch self {
        case .wait(let query), .waitGone(let query), .tap(let query), .doubleTap(let query), .press(let query, _),
            .assert(let query, _), .accessibilityAction(let query, _), .adjust(let query, _):
            query.selector
        case .type(let query, _, _): query?.selector
        case .exists(let selector), .scrollTo(let selector, _, _): selector
        case .swipe(_, let selector): selector
        default: nil
        }
    }

    public func replacingSelector(with selector: ElementSelector) -> Command {
        func query(_ query: ElementQuery) -> ElementQuery { ElementQuery(selector, timeout: query.timeout) }
        switch self {
        case .wait(let q): return .wait(query(q))
        case .waitGone(let q): return .waitGone(query(q))
        case .tap(let q): return .tap(query(q))
        case .doubleTap(let q): return .doubleTap(query(q))
        case .press(let q, let seconds): return .press(query(q), seconds: seconds)
        case .type(let q?, let text, let clear): return .type(query(q), text: text, clear: clear)
        case .exists: return .exists(selector)
        case .assert(let q, let expectation): return .assert(query(q), expectation)
        case .accessibilityAction(let q, let name): return .accessibilityAction(query(q), name: name)
        case .adjust(let q, let adjustment): return .adjust(query(q), adjustment)
        case .swipe(let direction, .some): return .swipe(direction, on: selector)
        case .scrollTo(_, let direction, let maxSwipes):
            return .scrollTo(selector, direction: direction, maxSwipes: maxSwipes)
        default: return self
        }
    }

    /// The app a launch, activate or target makes later steps act on.
    public var bundleIdentifier: String? {
        switch self {
        case .launch(let launch): launch.bundleIdentifier
        case .activate(let bundleIdentifier), .target(let bundleIdentifier): bundleIdentifier
        default: nil
        }
    }
}
