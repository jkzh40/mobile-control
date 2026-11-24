import Foundation
import MobileControlCore
import MobileControlKit
import MobileVision

/// The MCP server's tools. A tool that drives a device uses the device's
/// session, and starts one when it has none. The sessions this server started
/// stop when its input closes.
///
/// Output is shaped for a model: compact JSON, trees as compact text,
/// screenshots as JPEG scaled to 1024 px on the long edge, and each action's
/// screen changes so that a tree after every action is not needed.
final class MCPTools {
    private let projectRoot: String?
    private var started: [(launcher: SessionLauncher, record: SessionRecord)] = []

    init(projectRoot: String?) { self.projectRoot = projectRoot }

    static let definitions: [JSONValue] = [
        tool(
            "list_devices", "List the iOS devices and simulators Xcode knows, with their UDIDs.",
            ["query": string("Part of a device name or UDID.")]),
        tool(
            "list_apps", "List the apps installed on a device, with their bundle identifiers.",
            ["device": deviceProperty, "query": string("Part of an app name or bundle identifier.")]),
        tool(
            "start_session",
            """
            Start a runner session on the device. Other tools start one themselves; start one first to record \
            a device's screen through Xcode.
            """,
            [
                "device": deviceProperty,
                "video": boolean("Record the screen through Xcode until stop_session. Needed on a device."),
                "deviceLog": boolean(
                    "Record a device's log until stop_session, which writes each app's lines. Simulators stream theirs."
                ),
            ]),
        tool(
            "stop_session",
            "Stop the device's session. Returns its directory, Xcode's screen recordings and the device logs.",
            ["device": deviceProperty]),
        tool(
            "run_steps",
            """
            Run steps on an app, in order, stopping at the first that fails. Each step is an object whose action \
            names a command: tap, doubleTap, press, wait, waitGone, exists (selector, timeout); type (text, \
            and a selector, or none for the focused element); key (key: return, delete, tab or space); tapAt \
            (x, y, space); drag (x, y, endX, endY, space, velocity); gesture (space, touches: fingers as lists \
            of {x, y, t}); swipe (direction); elementAt (x, y, space); pause (seconds); waitStable (quiet, \
            timeout: wait until the tree holds still for quiet seconds); orientation (orientation: portrait, \
            landscapeLeft, ...); location (latitude, longitude); locationRoute (waypoints, speed, interval); \
            clearLocation; screenshot; tree (maxDepth); describe; audit; home; launch; terminate; idleWaits \
            (enabled). A selector is {ref} with a ref from tree, which taps at once, or {type, identifier, \
            label, value, index}. Each action reports changes by ref: added lines, changed attributes (moves grouped), removed elements. Every \
            result has appState; appExited, crash and logErrors report a crash and new log errors.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "initialState": .object([
                    "type": .string("string"), "enum": .array(["activate", "launch", "none"].map { .string($0) }),
                    "description": .string("activate keeps the running app, launch starts it fresh, none leaves it."),
                ]),
                "launchArguments": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "waitsForIdle": boolean("False stops XCTest waiting for the app to idle between actions."),
                "reportsChanges": boolean("False leaves out each action's screen changes. Defaults to true."),
                "treeFormat": .object([
                    "type": .string("string"), "enum": .array([.string("text"), .string("json")]),
                    "description": .string("How tree steps come back. Defaults to text."),
                ]),
                "steps": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"), "required": .array([.string("action")]),
                        "properties": .object(["action": string("The command.")]),
                    ]),
                ]),
            ], required: ["bundleIdentifier", "steps"]),
        tool(
            "screenshot",
            "Capture the screen as a JPEG, scaled down and optionally cropped. The full PNG stays in the artifacts.",
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "maxSize": integer("The image's long edge in pixels. Defaults to 1024; 0 keeps the full size."),
                "ref": string("Crop to this element of the last tree."),
                "region": .object([
                    "type": .string("object"),
                    "description": .string("Crop to this region in points: {x, y, width, height}."),
                ]),
            ], required: ["bundleIdentifier"]),
        tool(
            "tree",
            """
            The app's accessibility tree as text, one line per element: ref, type, "label", #identifier, \
            ="value", @x,y,widthxheight in points, disabled, selected. Act on an element with {"ref": "e12"}.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "maxDepth": integer("The deepest level to include."),
                "interactiveOnly": boolean("Only elements that take input: buttons, fields, switches, cells."),
                "root": string("The ref of the element whose subtree to return."),
                "maxElements": integer("The most elements to return."),
                "format": .object([
                    "type": .string("string"), "enum": .array([.string("text"), .string("json")]),
                    "description": .string("json returns every element with all its attributes."),
                ]),
            ], required: ["bundleIdentifier"]),
        tool(
            "element_at",
            """
            The elements at a coordinate, outermost first, with refs, identifiers, labels and frames: find what \
            a screenshot shows at a point. hittable is the deepest element's.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "x": .object(["type": .string("number")]), "y": .object(["type": .string("number")]),
                "space": .object([
                    "type": .string("string"), "enum": .array(["points", "pixels", "normalized"].map { .string($0) }),
                    "description": .string("pixels are a full screenshot's. Defaults to points."),
                ]),
            ], required: ["bundleIdentifier", "x", "y"]),
        tool(
            "see", "Read the screen with Apple Vision: text and controls, with pixel frames.",
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "icons": boolean("Add icon candidates, which take seconds more."),
            ], required: ["bundleIdentifier"]),
        tool(
            "location",
            """
            Simulate the device's location: latitude and longitude; or waypoints, speed and interval or \
            distance for a route that goes on moving; or clear. Needs no session.
            """,
            [
                "device": deviceProperty, "latitude": number(), "longitude": number(),
                "waypoints": .object([
                    "type": .string("array"), "description": .string("[{latitude, longitude}], at least two."),
                ]),
                "speed": number("Meters per second."), "interval": number("Seconds between updates."),
                "distance": number("Meters between updates."),
                "clear": boolean("Return the device to its real location."),
            ]),
        tool(
            "start_recording",
            "Record the screen until stop_recording. Simulators, and devices with devicectl's screen recording.",
            ["device": deviceProperty]),
        tool("stop_recording", "Stop recording. Returns the video's path.", ["device": deviceProperty]),
        tool(
            "clip_video", "Cut part of a recording, without re-encoding it. Returns the clip's path.",
            [
                "video": string("The recording's path."), "from": number("Seconds from its start."),
                "to": number("Seconds from its start."),
            ], required: ["video", "from", "to"]),
        tool(
            "journal",
            """
            Summarize the device's session: failures, crashes, log errors and the last steps. exportPlan \
            writes the steps that succeeded as a replayable plan.
            """,
            [
                "device": deviceProperty, "exportPlan": string("A path for the plan."),
                "lastSteps": integer("The most recent steps to list. Defaults to 30."),
            ]),
    ]

    func call(_ name: String, arguments: JSONValue) -> ToolResult {
        do {
            switch name {
            case "list_devices":
                return try .json(DeviceDiscovery.matching(arguments["query"]?.string, in: try DeviceDiscovery.list()))
            case "list_apps":
                return try .json(try automation(arguments).installedApps(matching: arguments["query"]?.string))
            case "start_session":
                return try .json(
                    try start(
                        automation(arguments),
                        options: SessionOptions(
                            recordsVideo: arguments["video"] == .bool(true),
                            recordsDeviceLog: arguments["deviceLog"] == .bool(true))))
            case "stop_session":
                let automation = try automation(arguments)
                guard let record = try automation.session() else {
                    return .text("\(automation.device.name) has no session", isError: true)
                }
                started.removeAll { $0.record.device.identifier == record.device.identifier }
                return try .json(try automation.launcher.stop(record))
            case "run_steps":
                let plan = Plan(
                    bundleIdentifier: try required(arguments, "bundleIdentifier"),
                    initialState: try arguments["initialState"]?.decode(InitialState.self) ?? .activate,
                    launchArguments: try arguments["launchArguments"]?.decode([String].self) ?? [],
                    waitsForIdle: arguments["waitsForIdle"] != .bool(false),
                    reportsChanges: arguments["reportsChanges"] != .bool(false),
                    commands: try (arguments["steps"] ?? .array([])).decode([Step].self))
                return try run(plan.steps, arguments, treeAsText: arguments["treeFormat"]?.string != "json")
            case "screenshot":
                return try screenshot(arguments)
            case "tree":
                return try tree(arguments)
            case "element_at":
                let point = Point(x: try number(arguments, "x"), y: try number(arguments, "y"))
                let space = try arguments["space"]?.decode(CoordinateSpace.self) ?? .points
                return try run(steps(arguments, .elementAt(point, space: space)), arguments)
            case "see":
                let report = try reportOf(steps(arguments, .screenshot), arguments)
                guard let screen = report.lastFile else { return try .json(report, isError: true) }
                let analyzer = MobileVisionAnalyzer(
                    configuration: MobileVisionConfiguration(detectsIcons: arguments["icons"] == .bool(true)))
                return try .json(try analyzer.analyze(imageAt: screen))
            case "location":
                return try location(arguments)
            case "start_recording":
                let automation = try automation(arguments)
                let directory = try automation.session()?.newRunDirectory() ?? Automation.newArtifactsDirectory()
                return try .json(try automation.startRecording(into: directory.appending(path: "recording.mp4")))
            case "stop_recording":
                let automation = try automation(arguments)
                guard let recording = try ScreenRecorder().recording(for: automation.device.identifier) else {
                    return .text("\(automation.device.name) is not recording", isError: true)
                }
                return .text(try automation.stopRecording(recording).path)
            case "clip_video":
                let source = URL(fileURLWithPath: try required(arguments, "video"))
                let from = try number(arguments, "from")
                let to = try number(arguments, "to")
                let clip = source.deletingLastPathComponent().appending(
                    path: "\(source.deletingPathExtension().lastPathComponent)-"
                        + String(format: "%.1fs-%.1fs.mp4", from, to))
                try VideoClip.cut(source, from: from, to: to, into: clip)
                return .text(clip.path)
            case "journal":
                return try journal(arguments)
            default:
                return .text("no tool \(name)", isError: true)
            }
        } catch {
            return .text(error.localizedDescription, isError: true)
        }
    }

    func shutdown() {
        for (launcher, record) in started { _ = try? launcher.stop(record) }
    }

    // MARK: - Tools

    private func tree(_ arguments: JSONValue) throws -> ToolResult {
        let depth = try arguments["maxDepth"]?.decode(Int.self)
        let report = try reportOf(steps(arguments, .tree(maxDepth: depth)), arguments)
        guard report.succeeded, case .tree(let tree)? = report.results.last?.output else {
            return try .json(report.compacted(), isError: true)
        }
        if arguments["format"]?.string == "json" { return try .json(tree) }
        let filter = TreeFilter(
            interactiveOnly: arguments["interactiveOnly"] == .bool(true), root: arguments["root"]?.string,
            maxElements: try arguments["maxElements"]?.decode(Int.self))
        if let root = filter.root, CompactTree.find(root, in: tree) == nil {
            return .text("the tree has no element \(root)", isError: true)
        }
        return .text(CompactTree.text(tree, filter: filter))
    }

    private func screenshot(_ arguments: JSONValue) throws -> ToolResult {
        let ref = arguments["ref"]?.string
        let commands: [Command] = (ref.map { [.exists(ElementSelector(ref: $0))] } ?? []) + [.screenshot]
        let report = try reportOf(
            Plan.steps(commands, on: try required(arguments, "bundleIdentifier")), arguments)
        guard report.succeeded, case .artifact(let artifact)? = report.results.last?.output,
            let path = artifact.path, let png = FileManager.default.contents(atPath: path)
        else { return try .json(report, isError: true) }
        var crop = try arguments["region"]?.decode(Frame.self)
        if let ref {
            let found = report.results.dropLast().last?.output
            guard case .element(let element)? = found, element.exists, let frame = element.frame else {
                return .text("no element \(ref) on the screen", isError: true)
            }
            crop = frame
        }
        let longEdge = try arguments["maxSize"]?.decode(Int.self) ?? ModelImage.defaultLongEdge
        var result = ToolResult.text(path)
        result.addImage(
            try ModelImage.jpeg(png: png, crop: crop, scale: artifact.scale ?? 1, longEdge: longEdge),
            mimeType: "image/jpeg")
        return result
    }

    private func location(_ arguments: JSONValue) throws -> ToolResult {
        let command: Command
        if arguments["clear"] == .bool(true) {
            command = .clearLocation
        } else if let waypoints = arguments["waypoints"] {
            let updates: LocationRoute.Updates =
                try arguments["distance"].map { .distance(try $0.decode(Double.self)) }
                ?? .interval(try arguments["interval"]?.decode(Double.self) ?? 1)
            command = .locationRoute(
                try LocationRoute(
                    waypoints: try waypoints.decode([Coordinate].self), speed: try number(arguments, "speed"),
                    updates: updates))
        } else {
            command = .location(
                try Coordinate(
                    latitude: try number(arguments, "latitude"), longitude: try number(arguments, "longitude")))
        }
        let report = try automation(arguments).run([Step(id: command.action, command)], options: SessionOptions())
        return try .json(report, isError: !report.succeeded)
    }

    private func journal(_ arguments: JSONValue) throws -> ToolResult {
        let automation = try automation(arguments)
        guard let session = try automation.session() else {
            return .text("\(automation.device.name) has no session", isError: true)
        }
        let entries = try session.journal.entries()
        guard let path = arguments["exportPlan"]?.string else {
            let lastSteps = try arguments["lastSteps"]?.decode(Int.self) ?? 30
            return .text(JournalExport.summary(entries, lastSteps: lastSteps))
        }
        let (plan, skipped) = JournalExport.plan(entries)
        guard let plan else { return .text("the journal has no step that succeeded", isError: true) }
        try JSONEncoder.prettyPrinted.encode(plan).write(to: URL(fileURLWithPath: path))
        return .text(
            ([("wrote \(path): \(plan.commands.count) steps")] + skipped.map { "skipped \($0)" })
                .joined(separator: "\n"))
    }

    // MARK: - Running

    private func automation(_ arguments: JSONValue) throws -> Automation {
        try Automation.configured(projectRoot: projectRoot, device: arguments["device"]?.string, team: nil)
    }

    /// Steps that bring the app forward, run command and report its changes.
    private func steps(_ arguments: JSONValue, _ command: Command) throws -> [Step] {
        Plan.steps([command], on: try required(arguments, "bundleIdentifier"), reportsChanges: true)
    }

    /// Runs steps in the device's session, starting one that lasts until shutdown.
    private func reportOf(_ steps: [Step], _ arguments: JSONValue) throws -> Report {
        let automation = try automation(arguments)
        if try automation.session() == nil { try start(automation, options: SessionOptions()) }
        return try automation.run(steps, options: SessionOptions())
    }

    @discardableResult
    private func start(_ automation: Automation, options: SessionOptions) throws -> SessionRecord {
        let record = try automation.launcher.start(on: automation.device, options: options)
        started.append((automation.launcher, record))
        return record
    }

    /// The report as compact JSON, with each screenshot as a scaled JPEG after it.
    private func run(_ steps: [Step], _ arguments: JSONValue, treeAsText: Bool = true) throws -> ToolResult {
        let report = try reportOf(steps, arguments)
        var result = try ToolResult.json(treeAsText ? report.compacted() : report, isError: !report.succeeded)
        for case .artifact(let artifact)? in report.results.map(\.output) where artifact.fileExtension == "png" {
            if let path = artifact.path, let png = FileManager.default.contents(atPath: path) {
                result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
            }
        }
        return result
    }

    private func number(_ arguments: JSONValue, _ key: String) throws -> Double {
        guard case .number(let value)? = arguments[key] else {
            throw MobileControlError.message("the tool needs \(key)")
        }
        return value
    }

    private func required(_ arguments: JSONValue, _ key: String) throws -> String {
        guard let value = arguments[key]?.string, !value.isEmpty else {
            throw MobileControlError.message("the tool needs \(key)")
        }
        return value
    }

    // MARK: - Schemas

    private static let deviceProperty = string("Device or simulator name or UDID. Defaults to the configured device.")
    private static let bundleProperty = string("The app's bundle identifier.")

    private static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func boolean(_ description: String) -> JSONValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    private static func integer(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    private static func number(_ description: String? = nil) -> JSONValue {
        .object(["type": .string("number")].merging(description.map { ["description": .string($0)] } ?? [:]) { $1 })
    }

    private static func tool(
        _ name: String, _ description: String, _ properties: [String: JSONValue], required: [String] = []
    ) -> JSONValue {
        .object([
            "name": .string(name), "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"), "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
            ]),
        ])
    }
}
