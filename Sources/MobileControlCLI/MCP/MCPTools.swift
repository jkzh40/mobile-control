import Foundation
import MobileControlCore
import MobileControlKit
import MobileVision

/// The MCP server's tools. A tool that drives a device uses the device's
/// session, and starts one when it has none. The sessions this server started
/// stop when its input closes.
final class MCPTools {
    private let projectRoot: String?
    private var started: [SessionRecord] = []
    /// Devices this server has built the runner for. Later sessions reuse that build.
    private var built: Set<String> = []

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
            "Start a runner session on the device. Other tools start one themselves; start one first to record video.",
            ["device": deviceProperty, "video": boolean("Record the screen until stop_session.")]),
        tool(
            "stop_session", "Stop the device's session. Returns the paths of its screen recordings.",
            ["device": deviceProperty]),
        tool(
            "run_steps",
            """
            Run steps on an app, in order, stopping at the first that fails. Each step is an object whose action \
            names a command: tap, doubleTap, press, wait, waitGone, exists (selector, timeout); type (text, \
            and a selector, or none for the focused element); key (key: return, delete, tab or space); tapAt (x, y, space); drag (x, y, endX, endY, space, velocity); gesture (space, touches: fingers as lists of {x, y, t}); \
            swipe (direction); elementAt (x, y, space); pause (seconds); screenshot; tree (maxDepth); describe; audit; home; launch; \
            terminate; idleWaits (enabled). A selector is {type, identifier, label, value, index}. Screenshots \
            come back as images.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "initialState": .object([
                    "type": .string("string"), "enum": .array(["activate", "launch", "none"].map { .string($0) }),
                    "description": .string("activate keeps the running app, launch starts it fresh, none leaves it."),
                ]),
                "launchArguments": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "waitsForIdle": boolean("False stops XCTest waiting for the app to idle between actions."),
                "steps": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"), "required": .array([.string("action")]),
                        "properties": .object(["action": string("The command.")]),
                    ]),
                ]),
            ], required: ["bundleIdentifier", "steps"]),
        tool(
            "screenshot", "Capture the device's screen as an image.",
            ["device": deviceProperty, "bundleIdentifier": bundleProperty], required: ["bundleIdentifier"]),
        tool(
            "tree", "The app's accessibility tree: each element's type, identifier, label, value and frame.",
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "maxDepth": .object(["type": .string("integer")]),
            ], required: ["bundleIdentifier"]),
        tool(
            "element_at",
            """
            The elements at a coordinate, outermost first, with identifiers, labels and frames: find what a \
            screenshot shows at a point, then target it by identifier or label. hittable is the deepest element's.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "x": .object(["type": .string("number")]), "y": .object(["type": .string("number")]),
                "space": .object([
                    "type": .string("string"), "enum": .array(["points", "pixels", "normalized"].map { .string($0) }),
                    "description": .string("pixels are a screenshot's. Defaults to points."),
                ]),
            ], required: ["bundleIdentifier", "x", "y"]),
        tool(
            "see", "Read the screen with Apple Vision: text, controls and icons, with pixel frames.",
            ["device": deviceProperty, "bundleIdentifier": bundleProperty], required: ["bundleIdentifier"]),
    ]

    func call(_ name: String, arguments: JSONValue) -> ToolResult {
        do {
            switch name {
            case "list_devices":
                let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                return .json(
                    DeviceDiscovery.matching(
                        arguments["query"]?.string, in: try DeviceDiscovery.list(currentDirectory: current)))
            case "list_apps":
                let device = try automation(arguments).device
                let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                return .json(
                    InstalledApps.matching(
                        arguments["query"]?.string,
                        in: try InstalledApps.list(on: device.identifier, currentDirectory: current)))
            case "start_session":
                let automation = try automation(arguments)
                let record = try start(automation, recordsVideo: arguments["video"] == .bool(true))
                return .json(record)
            case "stop_session":
                let automation = try automation(arguments)
                guard let record = try automation.launcher.store.session(for: automation.device.identifier) else {
                    return .text("\(automation.device.name) has no session", isError: true)
                }
                started.removeAll { $0.device == record.device }
                return .json(
                    try automation.launcher.stop(record, videosInto: Automation.newArtifactsDirectory()).map(\.path))
            case "run_steps":
                let plan = Plan(
                    bundleIdentifier: try required(arguments, "bundleIdentifier"),
                    initialState: try arguments["initialState"]?.decode(InitialState.self) ?? .activate,
                    launchArguments: try arguments["launchArguments"]?.decode([String].self) ?? [],
                    waitsForIdle: arguments["waitsForIdle"] != .bool(false),
                    commands: try (arguments["steps"] ?? .array([])).decode([Step].self))
                return try run(plan.steps, arguments)
            case "screenshot":
                return try run(steps(arguments, .screenshot), arguments)
            case "tree":
                let depth = try arguments["maxDepth"]?.decode(Int.self)
                return try run(steps(arguments, .tree(maxDepth: depth)), arguments)
            case "element_at":
                let point = Point(x: try number(arguments, "x"), y: try number(arguments, "y"))
                let space = try arguments["space"]?.decode(CoordinateSpace.self) ?? .points
                return try run(steps(arguments, .elementAt(point, space: space)), arguments)
            case "see":
                let report = try reportOf(steps(arguments, .screenshot), arguments)
                guard case .artifact(let artifact) = report.results.last?.output, let path = artifact.path else {
                    return .json(report, isError: true)
                }
                return .json(try MobileVisionAnalyzer().analyze(imageAt: URL(fileURLWithPath: path)))
            default:
                return .text("no tool \(name)", isError: true)
            }
        } catch {
            return .text(error.localizedDescription, isError: true)
        }
    }

    func shutdown() {
        for record in started {
            let launcher = try? SessionLauncher(layout: ProjectLayout.discover(explicit: projectRoot), team: nil)
            _ = try? launcher?.stop(record, videosInto: Automation.newArtifactsDirectory())
        }
    }

    // MARK: - Running

    private func automation(_ arguments: JSONValue) throws -> Automation {
        let config = try MobileControlConfigStore().load()
        return Automation(
            launcher: SessionLauncher(layout: try ProjectLayout.discover(explicit: projectRoot), team: config.team),
            device: try DeviceDiscovery.destination(arguments["device"]?.string, config: config))
    }

    private func steps(_ arguments: JSONValue, _ command: Command) throws -> [Step] {
        Plan(bundleIdentifier: try required(arguments, "bundleIdentifier"), commands: [Step(command)]).steps
    }

    /// Runs steps in the device's session, starting one that lasts until shutdown.
    private func reportOf(_ steps: [Step], _ arguments: JSONValue) throws -> Report {
        let automation = try automation(arguments)
        if try automation.launcher.store.session(for: automation.device.identifier) == nil {
            try start(automation, recordsVideo: false)
        }
        return try automation.run(steps, options: SessionOptions())
    }

    @discardableResult
    private func start(_ automation: Automation, recordsVideo: Bool) throws -> SessionRecord {
        let device = automation.device.identifier
        let record = try automation.launcher.start(
            on: automation.device,
            options: SessionOptions(reuseBuild: built.contains(device), recordsVideo: recordsVideo))
        built.insert(device)
        started.append(record)
        return record
    }

    /// The report as text, with each screenshot as an image after it.
    private func run(_ steps: [Step], _ arguments: JSONValue) throws -> ToolResult {
        let report = try reportOf(steps, arguments)
        var result = ToolResult.json(report, isError: !report.succeeded)
        for case .artifact(let artifact)? in report.results.map(\.output) where artifact.fileExtension == "png" {
            if let path = artifact.path, let png = FileManager.default.contents(atPath: path) { result.addImage(png) }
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
