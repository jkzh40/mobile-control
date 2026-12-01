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

    /// How to use the tools, once, for the client: Pi returns it from
    /// describeNamespace and lists its first line for the server.
    static let instructions = """
        Drives installed iPhone and iPad apps on devices and simulators through an XCUITest runner.
        1. Call tree to read the screen. Each line starts with a ref such as e12.
        2. Act with run_steps, with {"ref": "e12"} as the selector. A ref skips XCUITest's element query, which \
        takes about a second.
        3. Read each action's changes instead of calling tree again. Call tree when changes.settled is false or \
        lines were omitted.
        4. Check status, appExited, crash and logErrors in every result.
        5. Take a screenshot only for what the tree does not show, and crop it with ref or region.
        6. Wait with waitStable or wait, not pause.
        7. On a screen the tree does not describe, such as a game or a map, read it with see, find text or an \
        icon with find, wait with wait_for_screen, and act with tapAt in pixels at a match's center.
        8. Call journal at the end for a summary of the session, or a plan that replays it.
        A tool starts the device's session when it has none. The sessions the server started stop when it exits.
        """

    static let definitions: [JSONValue] = [
        tool(
            "list_devices", "List the iOS devices and simulators, with their UDIDs, kinds and availability.",
            ["query": string("Part of a device name or UDID.")], readOnly: true),
        tool(
            "list_apps", "List the apps installed on a device, with their bundle identifiers.",
            ["device": deviceProperty, "query": string("Part of an app name or bundle identifier.")], readOnly: true),
        tool(
            "start_session",
            """
            Start a runner session on the device. Other tools start one when they need it. Start one here only to \
            record a device's log for the whole session.
            """,
            [
                "device": deviceProperty,
                "deviceLog": boolean(
                    "Record a device's log until stop_session, which writes each app's lines. Simulators stream theirs."
                ),
            ]),
        tool(
            "stop_session",
            "Stop the device's session. Returns its directory and the device's app logs.",
            ["device": deviceProperty]),
        tool(
            "run_steps",
            """
            Run steps on an app in order, stopping at the first that fails. A step is {"action": ..., fields}. \
            An optional "id" names its result.
            Selector: {"ref": "e12"} from tree, or {type, identifier, label, value, index}.
            Element: tap, doubleTap, wait, waitGone, exists (selector, timeout 5). press (selector, timeout, \
            seconds 1). type (text, optional selector: without one it types into the focused element).
            Touch: key (return, delete, tab or space). swipe (direction up, down, left or right, optional selector). \
            tapAt (x, y, space). drag (x, y, endX, endY, space, velocity slow, default, fast or points per second, \
            pressSeconds, holdSeconds). gesture (touches: each finger a list of {x, y, t}, space).
            space: points (default), normalized from 0 to 1, or pixels of a full screenshot. A gesture takes points \
            or normalized.
            Wait: waitStable (quiet 0.3, timeout 5) waits until the tree holds still. pause (seconds).
            Device: orientation (portrait, portraitUpsideDown, landscapeLeft, landscapeRight). location (latitude, \
            longitude). locationRoute (waypoints [{latitude, longitude}], speed in m/s, interval in s or distance \
            in m). clearLocation.
            System, over whichever app is in front: button (button home, volumeUp, volumeDown, action or camera). \
            openURL (url). siri (text). appearance (light or dark). show (surface appSwitcher, notificationCenter, \
            controlCenter or spotlight); then read and tap it in com.apple.springboard with initialState none.
            App: launch (bundleIdentifier, arguments, environment). activate, target (bundleIdentifier). \
            terminate. idleWaits (enabled).
            Read: screenshot, which returns an image. tree (maxDepth). elementAt (x, y, space). describe. audit.
            Each result has status, appState and output. An action also has changes: added lines, changed \
            attributes by ref, moved groups and removed refs. appExited, crash and logErrors report a crash and \
            new log errors.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "initialState": .object([
                    "type": .string("string"), "enum": .array(["activate", "launch", "none"].map { .string($0) }),
                    "description": .string(
                        "activate (default) brings the app forward and launches it when needed. launch restarts it. "
                            + "none leaves it as it is."),
                ]),
                "launchArguments": .object([
                    "type": .string("array"), "items": .object(["type": .string("string")]),
                    "description": .string("Arguments for initialState launch."),
                ]),
                "launchEnvironment": .object([
                    "type": .string("object"), "additionalProperties": .object(["type": .string("string")]),
                    "description": .string("Environment variables for initialState launch."),
                ]),
                "waitsForIdle": boolean(
                    "False stops XCTest waiting for the app to idle around each action. Use it while the app animates."),
                "reportsChanges": boolean("False leaves out each action's changes. Defaults to true."),
                "treeFormat": .object([
                    "type": .string("string"), "enum": .array([.string("text"), .string("json")]),
                    "description": .string("How tree steps come back. Defaults to text."),
                ]),
                "steps": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"), "required": .array([.string("action")]),
                        "description": .string("A step: its action and that action's fields."),
                        "properties": .object(["action": string("The command."), "id": string("Names the result.")]),
                    ]),
                ]),
            ], required: ["bundleIdentifier", "steps"]),
        tool(
            "screenshot",
            """
            Capture the screen as a JPEG, 1024 px on the long edge unless maxSize says otherwise. Crop it to a ref \
            or a region. Use it for what tree does not show: images, colour, rendered content. The full PNG stays \
            in the session directory.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "maxSize": integer("The long edge in pixels. 0 keeps the full size."),
                "ref": string("Crop to this element of a tree."),
                "region": .object([
                    "type": .string("object"),
                    "description": .string("Crop to this region in points: {x, y, width, height}."),
                ]),
            ], required: ["bundleIdentifier"], readOnly: true),
        tool(
            "tree",
            """
            Read the app's accessibility tree as text, one line per element: ref, type, "label", #identifier, \
            ="value", @x,y,widthxheight in points, then disabled or selected. Pass a ref to run_steps as \
            {"ref": "e12"}. A ref names its element for the whole session.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "maxDepth": integer("The deepest level to include."),
                "interactiveOnly": boolean("Only elements that take input: buttons, fields, switches, cells."),
                "root": string("The ref of the element whose subtree to return."),
                "maxElements": integer("The most elements to return."),
                "format": .object([
                    "type": .string("string"), "enum": .array([.string("text"), .string("json")]),
                    "description": .string("json returns every element with all its attributes, many times larger."),
                ]),
            ], required: ["bundleIdentifier"], readOnly: true),
        tool(
            "element_at",
            """
            List the elements at a point, outermost first, with refs, identifiers, labels and frames. Use it to name \
            what a screenshot shows at a point. hittable says whether the innermost element takes taps.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "x": number("The point's x in space."), "y": number("The point's y in space."),
                "space": .object([
                    "type": .string("string"), "enum": .array(["points", "pixels", "normalized"].map { .string($0) }),
                    "description": .string("points (default), pixels of a full screenshot, or normalized from 0 to 1."),
                ]),
            ], required: ["bundleIdentifier", "x", "y"], readOnly: true),
        tool(
            "see",
            """
            Read the screen with Apple Vision: text and rectangular controls, with frames in screenshot pixels. Use it for text the tree lacks, such as in maps, documents or games.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "icons": boolean("Add icon candidates, which take seconds more."),
                "objects": boolean("Add regions that stand out as objects, for screens without a tree."),
                "barcodes": boolean("Add QR codes and barcodes, with their payloads as labels."),
                "overlay": boolean("Also return the screenshot with a box over each element."),
            ], required: ["bundleIdentifier"], readOnly: true),
        tool(
            "find",
            """
            Find text, or a reference image anywhere on the screen at 0.75 to 1.5 times its size. Returns matches \
            ranked by score, with frames in screenshot pixels: tap one with tapAt in pixels at its center.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "text": string("Text to find, matched loosely."),
                "reference": string("The path of a reference image, such as an icon cropped from a screenshot."),
                "region": .object([
                    "type": .string("object"),
                    "description": .string("Search only this region in points: {x, y, width, height}."),
                ]),
                "overlay": boolean("Also return the screenshot with a box over each match."),
            ], required: ["bundleIdentifier"], readOnly: true),
        tool(
            "wait_for_screen",
            """
            Wait until the screen's pixels hold still, or until Apple Vision reads text on it, or no longer does. \
            The pixel counterpart of waitStable and wait, for screens the tree does not describe, such as games. \
            Returns the scene: its frame's file, the text and controls read, and how long it took to settle.
            """,
            [
                "device": deviceProperty, "text": string("Text to wait for, matched loosely."),
                "gone": boolean("Wait until text is no longer on the screen."),
                "quiet": number("Seconds without a change that count as settled. Defaults to 0.3."),
                "timeout": number("Seconds to wait. Defaults to 10."),
            ], readOnly: true),
        tool(
            "compare",
            """
            Compare a region of the screen with a reference image scaled to fill it. Returns score, the grey and \
            edge correlations, colour difference and feature-print distance. Use it to check what a slot shows.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "reference": string("The path of the reference image."),
                "region": .object([
                    "type": .string("object"), "description": .string("The region in points: {x, y, width, height}."),
                ]),
            ], required: ["bundleIdentifier", "reference", "region"], readOnly: true),
        tool(
            "location",
            """
            Simulate the device's location, on a device or a simulator, with or without a session. Pass latitude and \
            longitude, or waypoints and speed for a route that goes on moving, or clear.
            """,
            [
                "device": deviceProperty, "latitude": number("Decimal degrees."),
                "longitude": number("Decimal degrees."),
                "waypoints": .object([
                    "type": .string("array"), "description": .string("At least two [{latitude, longitude}]."),
                ]),
                "speed": number("Meters per second."), "interval": number("Seconds between updates. Defaults to 1."),
                "distance": number("Meters between updates, instead of interval."),
                "clear": boolean("Return the device to its real location."),
            ]),
        tool(
            "start_recording",
            """
            Record the screen into an H.264 video until stop_recording, on any device or simulator. It records \
            from the session's frames, starting a session when the device has none.
            """,
            [
                "device": deviceProperty,
                "quality": number("JPEG quality of the frames, above 0 to 1. Defaults to 0.6."),
                "fps": number("The most frames a second. Defaults to 60."),
            ]),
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
            Summarize the device's session: failures, crashes, the most frequent log errors and the last steps. \
            exportPlan writes the steps that succeeded as a plan that replays them.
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
                        options: SessionOptions(recordsDeviceLog: arguments["deviceLog"] == .bool(true))))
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
                    launchEnvironment: try arguments["launchEnvironment"]?.decode([String: String].self) ?? [:],
                    waitsForIdle: arguments["waitsForIdle"] != .bool(false),
                    reportsChanges: arguments["reportsChanges"] != .bool(false),
                    commands: try (arguments["steps"] ?? .array([])).decode([Step].self))
                try plan.checkIds()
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
                let (screen, _) = try screenshotFile(arguments)
                let analyzer = MobileVisionAnalyzer(
                    configuration: MobileVisionConfiguration(
                        detectsIcons: arguments["icons"] == .bool(true),
                        detectsBarcodes: arguments["barcodes"] == .bool(true),
                        detectsObjects: arguments["objects"] == .bool(true)))
                let result = try analyzer.analyze(imageAt: screen)
                return try withOverlay(.json(result), arguments, screen, VisionOverlay.boxes(result))
            case "find":
                let (screen, scale) = try screenshotFile(arguments)
                let region = try arguments["region"]?.decode(Frame.self)
                let result = try MobileVisionAnalyzer().find(
                    query: arguments["text"]?.string,
                    referenceImageAt: arguments["reference"]?.string.map { URL(fileURLWithPath: $0) },
                    screenshotAt: screen,
                    templates: TemplateMatchConfiguration(
                        region: region.map {
                            MobileVisionFrame(
                                x: $0.x * scale, y: $0.y * scale, width: $0.width * scale, height: $0.height * scale)
                        }))
                return try withOverlay(.json(result), arguments, screen, VisionOverlay.boxes(result))
            case "wait_for_screen":
                return try waitForScreen(arguments)
            case "compare":
                let (screen, scale) = try screenshotFile(arguments)
                let region = try (arguments["region"] ?? .null).decode(Frame.self)
                return try .json(
                    try RegionComparator.compare(
                        try ScreenImage.upright(at: URL(fileURLWithPath: try required(arguments, "reference"))),
                        in: try ScreenImage.upright(at: screen),
                        region: MobileVisionFrame(
                            x: region.x * scale, y: region.y * scale, width: region.width * scale,
                            height: region.height * scale)))
            case "location":
                return try location(arguments)
            case "start_recording":
                let automation = try automation(arguments)
                let request = try FrameRequest(
                    quality: try arguments["quality"]?.decode(Double.self) ?? FrameRequest.defaultQuality,
                    framesPerSecond: try arguments["fps"]?.decode(Double.self) ?? FrameRequest.defaultFramesPerSecond)
                let file = try automation.defaultRecordingFile()
                if try automation.session() == nil { try start(automation, options: SessionOptions()) }
                let worker = try RecordWorkerCommand.arguments(
                    device: automation.device.identifier, file: file, request: request)
                return try .json(try automation.startRecording(into: file, worker: worker, options: SessionOptions()))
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

    private func waitForScreen(_ arguments: JSONValue) throws -> ToolResult {
        let automation = try automation(arguments)
        if try automation.session() == nil { try start(automation, options: SessionOptions()) }
        guard let session = try automation.session() else {
            return .text("\(automation.device.name) has no session", isError: true)
        }
        let expectation = try ScreenExpectation(text: arguments["text"]?.string, gone: arguments["gone"] == .bool(true))
        let timeout = try arguments["timeout"]?.decode(Double.self) ?? 10
        let quiet = try arguments["quiet"]?.decode(Double.self) ?? 0.3
        let scene = try ScreenWatcher.wait(
            for: expectation, session: session, request: try FrameRequest(),
            thresholds: ChangeGate.Thresholds(settle: quiet, longest: max(2, quiet)),
            analyzer: MobileVisionAnalyzer(configuration: MobileVisionConfiguration(recognitionLevel: .fast)),
            directory: session.newRunDirectory(), timeout: timeout)
        return try .json(scene)
    }

    /// A screenshot's file and its pixels per point.
    private func screenshotFile(_ arguments: JSONValue) throws -> (URL, Double) {
        let report = try reportOf(steps(arguments, .screenshot), arguments)
        guard let screen = report.lastFile, case .artifact(let artifact)? = report.results.last?.output else {
            throw MobileControlError.message("the screenshot failed: \(report.results.last?.error ?? "")")
        }
        return (screen, artifact.scale ?? 1)
    }

    /// result, with the screenshot and boxes after it as a JPEG when asked.
    private func withOverlay(
        _ result: ToolResult, _ arguments: JSONValue, _ screen: URL, _ boxes: [VisionOverlay.Box]
    ) throws -> ToolResult {
        guard arguments["overlay"] == .bool(true) else { return result }
        var result = result
        let png = try VisionOverlay.png(try ScreenImage.upright(at: screen), boxes: boxes)
        result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
        return result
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

    /// readOnly marks a tool that changes neither the device nor the app,
    /// which a client can run without asking. None reaches beyond the Mac
    /// and its devices.
    private static func tool(
        _ name: String, _ description: String, _ properties: [String: JSONValue], required: [String] = [],
        readOnly: Bool = false
    ) -> JSONValue {
        .object([
            "name": .string(name), "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"), "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
            ]),
            "annotations": .object(["readOnlyHint": .bool(readOnly), "openWorldHint": .bool(false)]),
        ])
    }
}
