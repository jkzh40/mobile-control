import Foundation
import MobileControlCore
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers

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
        7. On a screen the tree does not describe, such as a game or a map, read it with see, and act and wait \
        with a selector of text or an image: {"text": "Play"}, which finds it on a screenshot.
        8. Call journal for a summary of the session, with since set to the last call's next for what is new.
        9. To replay a flow, call journal with mark {"start": name} before it and {"stop": name} after it, then \
        with exportPlan and marked. Replay it with run_plan.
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
            An optional "id" names its result. "optional": true reports a failure as skipped and goes on. \
            "retry": {"times", "delay" 0.5} plays a failed step again \
            while its action did not run: for wait, waitGone, exists, assert, tap, doubleTap, press, waitStable, \
            find, compare and waitScreen.
            Selector: {"ref": "e12"} from tree, or {type, identifier, label, value, index}, each exact, with \
            identifierPrefix, labelContains and valueContains (ignoring case), labelMatches and valueMatches (a \
            whole-text regular expression), and within, a selector for an ancestor. On a screen the tree \
            does not describe: {"text": ...} or {"image": path}, with minimumScore 0.8, region, space and index, \
            for tap, doubleTap, press, wait, waitGone and exists. They act on the match found on a screenshot.
            Element: tap, doubleTap, wait, waitGone, exists (selector, timeout 5). press (selector, timeout, \
            seconds 1). type (text, optional selector: without one it types into the focused element).
            assert (selector, timeout 0, and exists, value, label, valueContains, labelContains, enabled, selected, \
            hittable or count) fails \
            with the actual values unless the element meets each expectation.
            Touch: key (return, delete, tab or space). swipe (direction up, down, left or right, optional selector). \
            scrollTo (selector, direction up, maxSwipes 10) swipes the selector's within element, or the app, until \
            the element shows, and returns it with its ref. \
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
            controlCenter or spotlight); then read and tap it in com.apple.springboard with initialState none. \
            alert (button, timeout 5) taps the button with that exact label on the front alert, SpringBoard's, such \
            as a permission prompt, or the app's.
            Simulator only: permission (service, access grant, revoke or reset, bundleIdentifier) through simctl \
            privacy. push (bundleIdentifier, payload object with aps, or path). statusBar (time, batteryLevel, \
            batteryState, wifiBars, cellularBars, operatorName, or clear true). clipboard (text sets it; without \
            text it returns the clipboard's text). biometric (event enroll, unenroll, match or fail); match and \
            fail answer the Face ID or Touch ID prompt in front.
            App: launch (bundleIdentifier, arguments, environment). activate, target (bundleIdentifier). \
            terminate. idleWaits (enabled). install (path of a .app or .ipa on the Mac). uninstall \
            (bundleIdentifier). resetApp (bundleIdentifier, path) uninstalls and installs again, which clears the \
            app's data: a device needs path, a simulator reinstalls its installed bundle without one.
            Read: screenshot, which returns an image. tree (maxDepth). elementAt (x, y, space). describe. audit.
            Screen, read with Apple Vision on the Mac: see, find, compare and waitScreen take the fields of the \
            see, find, compare and wait_for_screen tools.
            Plan: runPlan (path, variables) plays another plan file's start step and commands in place, their ids \
            prefixed with the step's. ${NAME} in a step's strings takes its value from variables or the server's \
            environment. Results show the value of a variable named in secrets as ${NAME}.
            Each result has status, appState and output. An action also has changes: added lines, changed \
            attributes by ref, moved groups and removed refs. appExited, crash and logErrors report a crash and \
            new log errors. A failed step has context: the interactive tree and the elements closest to its \
            selector, or a screenshot.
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
                "failureContext": .object([
                    "type": .string("string"), "enum": .array(["tree", "screenshot", "none"].map { .string($0) }),
                    "description": .string(
                        "What a failed step that looks at the app adds as context: tree (default), the interactive "
                            + "tree and the elements closest to its selector, or a screenshot when the tree is empty. "
                            + "screenshot returns an image. none adds nothing."),
                ]),
                "treeFormat": .object([
                    "type": .string("string"), "enum": .array([.string("text"), .string("json")]),
                    "description": .string("How tree steps come back. Defaults to text."),
                ]),
                "variables": variablesProperty,
                "secrets": secretsProperty,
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
            "run_plan",
            """
            Run a plan file, such as a saved login flow, in the device's session, as the CLI's run does. Returns \
            succeeded, the count of steps played with the finally steps, the first failed step with its error and \
            context, and the last command's changes. \
            The full report stays in report.json in the run's directory, whose path the reply gives.
            """,
            [
                "device": deviceProperty,
                "path": string("The plan file: absolute, or relative to the server's working directory."),
                "variables": variablesProperty,
                "secrets": secretsProperty,
                "verbose": boolean("Return every step's result, as run_steps does."),
            ], required: ["path"]),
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
            Read the screen with Apple Vision: text and rectangular controls, with frames in screenshot pixels. Use it \
            for text the tree lacks, such as in maps, documents or games. Runs a see step.
            """,
            readingProperties.merging([
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "overlay": boolean("Also return the screenshot with a box over each element."),
            ]) { $1 }, required: ["bundleIdentifier"], readOnly: true),
        tool(
            "find",
            """
            Find text, or a reference image anywhere on the screen at scaleMin to scaleMax times its size. Returns \
            matches ranked by score, with frames in screenshot pixels: tap one with tapAt in pixels at its center. \
            Fails when nothing matches. Runs a find step.
            """,
            readingProperties.merging([
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "text": string("Text to find, matched loosely."),
                "reference": string("The path of a reference image, such as an icon cropped from a screenshot."),
                "region": regionProperty("Search only this region: {x, y, width, height}."), "space": spaceProperty,
                "limit": integer("The most matches to return. Defaults to 10."),
                "minimumScore": number("The lowest fuzzy text score to return, from 0 to 1. Defaults to 0.45."),
                "minimumTemplateScore": number("The lowest reference score to return, from 0 to 1. Defaults to 0.8."),
                "scaleMin": number("The reference's smallest size, times its own. Defaults to 0.75."),
                "scaleMax": number("The reference's largest size, times its own. Defaults to 1.5."),
                "overlay": boolean("Also return the screenshot with a box over each match."),
            ]) { $1 }, required: ["bundleIdentifier"], readOnly: true),
        tool(
            "wait_for_screen",
            """
            Wait until the screen's pixels hold still, or until Apple Vision reads text on it, or no longer does. \
            The pixel counterpart of waitStable and wait, for screens the tree does not describe, such as games. \
            Returns the scene: its frame's file, the text and controls read, and how long it took to settle. Runs \
            a waitScreen step.
            """,
            readingProperties.merging([
                "device": deviceProperty, "text": string("Text to wait for, matched loosely."),
                "gone": boolean("Wait until text is no longer on the screen."),
                "minimumScore": number("The lowest fuzzy text score that counts as a match. Defaults to 0.8."),
                "quiet": number("Seconds without a change that count as settled. Defaults to 0.3."),
                "longest": number("Seconds of change after which the newest frame is taken anyway. Defaults to 2."),
                "timeout": number("Seconds to wait. Defaults to 10."),
            ]) { $1 }, readOnly: true),
        tool(
            "watch",
            """
            Watch the screen for seconds or until scenes: each time its pixels change and settle, Apple Vision \
            reads the newest frame. Returns each scene's time in seconds, its text and controls with frames in \
            pixels, and its frame's file, then the watch's totals. Use it to follow a sequence, such as an \
            animation, a game round or a carousel, that wait_for_screen would see one scene of.
            """,
            readingProperties.merging([
                "device": deviceProperty,
                "seconds": number("Seconds to watch, up to \(Int(WatchArguments.longestSeconds))."),
                "scenes": integer("The most scenes to take, up to \(WatchArguments.mostScenes)."),
                "quiet": number("Seconds without a change that count as settled. Defaults to 0.3."),
                "longest": number("Seconds of change after which the newest frame is taken anyway. Defaults to 2."),
                "images": boolean(
                    "Also return up to \(MCPTools.watchImages) frames, spread over the scenes, as scaled JPEGs."),
            ]) { $1 }, required: ["seconds", "scenes"], readOnly: true),
        tool(
            "compare",
            """
            Compare a region of the screen with a reference image scaled to fill it. Returns score, the grey and \
            edge correlations, colour difference and feature-print distance. Fails below minimumScore. Use it to \
            check what a slot shows. Runs a compare step.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "reference": string("The path of the reference image."),
                "region": regionProperty("The region: {x, y, width, height}."), "space": spaceProperty,
                "minimumScore": number("The lowest score that passes, from 0 to 1. Defaults to 0.8."),
                "overlay": boolean("Also return the screenshot with the region boxed."),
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
            Summarize the device's session: failures, crashes, marks, runs, the most frequent log errors and the \
            last steps. Each entry shows its sequence number, and the summary ends with next, the cursor for since. \
            exportPlan writes the steps whose action ran as a plan that replays them, without read-only steps and \
            prologue steps that repeat the app's state. run, lastRun or marked limits it to one run or mark. \
            mark starts or stops a named range of the journal, and does nothing else.
            """,
            [
                "device": deviceProperty, "exportPlan": string("A path for the plan."),
                "run": string("Export the steps of this run, as the summary names it."),
                "lastRun": boolean("Export the steps of the last run."),
                "marked": string("Export the steps inside the last mark of this name."),
                "keepReads": boolean("Keep tree, screenshot, describe, exists, elementAt and see steps in the plan."),
                "since": integer("Summarize only the entries after this sequence number: the last call's next."),
                "lastSteps": integer("The most recent steps to list. Defaults to 30."),
                "mark": .object([
                    "type": .string("object"),
                    "description": .string(
                        "{\"start\": name} or {\"stop\": name}. Marks nest, and do not overlap partly."),
                ]),
            ]),
    ]

    func call(_ name: String, arguments: JSONValue) -> ToolResult {
        do {
            switch name {
            case "list_devices":
                let query = try arguments.arguments(QueryArguments.self).query
                return try .json(DeviceDiscovery.matching(query, in: try DeviceDiscovery.list()))
            case "list_apps":
                let request = try arguments.arguments(AppsArguments.self)
                return try .json(try automation(request.device).installedApps(matching: request.query))
            case "start_session":
                let request = try arguments.arguments(SessionArguments.self)
                return try .json(try start(automation(request.device), options: request.options))
            case "stop_session":
                let automation = try automation(try arguments.arguments(DeviceArguments.self).device)
                guard let record = try automation.session() else {
                    return .text("\(automation.device.name) has no session", isError: true)
                }
                started.removeAll { $0.record.device.identifier == record.device.identifier }
                return try .json(try automation.launcher.stop(record))
            case "run_steps":
                let request = try arguments.arguments(RunStepsArguments.self)
                let planned = try request.plan().run(
                    variables: try Self.values(request.variables, secrets: request.secrets),
                    secrets: Set(request.secrets ?? []))
                return try result(of: try reportOf(planned, request.device), treeAsText: request.treeFormat != .json)
            case "run_plan":
                return try runPlan(try arguments.arguments(RunPlanArguments.self))
            case "screenshot":
                return try screenshot(try arguments.arguments(ScreenshotArguments.self))
            case "tree":
                return try tree(try arguments.arguments(TreeArguments.self))
            case "element_at":
                let request = try CommandArguments("elementAt", from: arguments, app: true)
                return try run(try steps(request), request.device)
            case "see", "find", "compare":
                return try screenStep(try CommandArguments(name, from: arguments, app: true))
            case "wait_for_screen":
                return try screenStep(try CommandArguments("waitScreen", from: arguments, app: false))
            case "watch":
                return try watch(try arguments.arguments(WatchArguments.self))
            case "location":
                return try location(arguments)
            case "start_recording":
                let request = try arguments.arguments(RecordingArguments.self)
                let automation = try automation(request.device)
                let frames = try request.request()
                let file = try automation.defaultRecordingFile()
                try ensureSession(automation)
                let worker = try RecordWorkerCommand.arguments(
                    device: automation.device.identifier, file: file, request: frames)
                return try .json(try automation.startRecording(into: file, worker: worker, options: SessionOptions()))
            case "stop_recording":
                let automation = try automation(try arguments.arguments(DeviceArguments.self).device)
                guard let recording = try ScreenRecorder().recording(for: automation.device.identifier) else {
                    return .text("\(automation.device.name) is not recording", isError: true)
                }
                return .text(try automation.stopRecording(recording).path)
            case "clip_video":
                let request = try arguments.arguments(ClipArguments.self)
                let source = URL(fileURLWithPath: request.video)
                let clip = VideoClip.defaultFile(for: source, from: request.from, to: request.to)
                try VideoClip.cut(source, from: request.from, to: request.to, into: clip)
                return .text(clip.path)
            case "journal":
                return try journal(try arguments.arguments(JournalArguments.self))
            default:
                return .text("no tool \(name)", isError: true)
            }
        } catch let error as DecodingError {
            return .text(Self.describe(error), isError: true)
        } catch {
            return .text(error.localizedDescription, isError: true)
        }
    }

    /// What is wrong with a tool's arguments, which Foundation's own
    /// description of a DecodingError leaves out.
    private static func describe(_ error: DecodingError) -> String {
        let context: DecodingError.Context
        switch error {
        case .dataCorrupted(let c), .keyNotFound(_, let c), .typeMismatch(_, let c), .valueNotFound(_, let c):
            context = c
        @unknown default: return error.localizedDescription
        }
        let path = context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    }

    func shutdown() {
        for (launcher, record) in started { _ = try? launcher.stop(record) }
    }

    // MARK: - Tools

    private func tree(_ request: TreeArguments) throws -> ToolResult {
        let steps = Plan.steps([.tree(maxDepth: request.maxDepth)], on: request.bundleIdentifier)
        let report = try reportOf(steps, request.device)
        guard report.succeeded, case .tree(let tree)? = report.results.last?.output else {
            return try .json(report.compacted(), isError: true)
        }
        if request.format == .json { return try .json(tree) }
        let filter = request.filter
        if let root = filter.root, CompactTree.find(root, in: tree) == nil {
            return .text("the tree has no element \(root)", isError: true)
        }
        return .text(CompactTree.text(tree, filter: filter))
    }

    private struct PlanSummary: Encodable {
        let succeeded: Bool
        let steps: Int
        let report: String
        let failed: StepResult?
        let changes: ScreenChanges?
    }

    private func runPlan(_ request: RunPlanArguments) throws -> ToolResult {
        let plan = absolute(request.path)
        let planned = try Plan.read(plan).run(
            variables: try Self.values(request.variables, secrets: request.secrets),
            secrets: Set(request.secrets ?? []), file: plan)
        let report = try reportOf(planned, request.device)
        let file = URL(fileURLWithPath: report.artifacts).appending(path: "report.json")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.prettyPrinted.encode(report).write(to: file)
        if request.verbose == true { return try result(of: report) }
        let compacted = report.compacted()
        let failed = compacted.allResults.first { $0.status == .failed }
        var result = try ToolResult.json(
            PlanSummary(
                succeeded: report.succeeded, steps: report.allResults.count, report: file.path, failed: failed,
                changes: report.results.last?.changes),
            isError: !report.succeeded)
        if let path = failed?.context?.screenshot, let png = FileManager.default.contents(atPath: path) {
            result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
        }
        return result
    }

    private func screenshot(_ request: ScreenshotArguments) throws -> ToolResult {
        let crop = try ScreenshotCrop(
            ref: request.ref, region: request.region, longEdge: request.maxSize ?? ModelImage.defaultLongEdge,
            type: .jpeg)
        let report = try reportOf(Plan.steps(crop.commands, on: request.bundleIdentifier), request.device)
        guard report.succeeded else { return try .json(report, isError: true) }
        let (path, image) = try crop.image(from: report)
        var result = ToolResult.text(path)
        result.addImage(image, mimeType: "image/jpeg")
        return result
    }

    /// The most frames watch returns as images: each costs the model far more
    /// than a scene's text.
    static let watchImages = 4

    /// A scene as a model reads it: text and controls as label @x,y,widthxheight
    /// in pixels. A watch that reads no controls leaves their list out.
    private struct CompactScene: Encodable {
        let time: Double
        let sequence: Int
        let settled: Bool
        let file: String
        let text: [String]
        let controls: [String]?

        init(_ scene: ScreenScene, controls read: Bool) {
            time = (scene.time * 100).rounded() / 100
            sequence = scene.sequence
            settled = scene.provenance.settled
            file = scene.file
            let elements = scene.analysis?.elements ?? []
            func line(_ element: MobileVisionElement) -> String {
                let f = element.frame
                let box = "@\(Int(f.x)),\(Int(f.y)),\(Int(f.width))x\(Int(f.height))"
                return element.label.map { "\($0) \(box)" } ?? box
            }
            text = elements.filter { $0.kind == .text }.map(line)
            controls = read ? elements.filter { $0.kind == .control }.map(line) : nil
        }
    }

    private func watch(_ request: WatchArguments) throws -> ToolResult {
        let thresholds = try request.thresholds()
        let automation = try automation(request.device)
        let session = try ensureSession(automation)
        let scenes = Locked<[ScreenScene]>([])
        let totals = try ScreenWatcher.watch(
            session: session, request: try FrameRequest(), thresholds: thresholds,
            analyzer: MobileVisionAnalyzer(request.reading), directory: session.newRunDirectory(),
            seconds: request.seconds, scenes: request.scenes
        ) { scene in scenes.modify { $0.append(scene) } }
        let taken = scenes.get()
        struct Reply: Encodable {
            let scenes: [CompactScene]
            let totals: WatchTotals
        }
        var result = try ToolResult.json(
            Reply(scenes: taken.map { CompactScene($0, controls: request.reading.controls) }, totals: totals))
        if request.images == true {
            for scene in Self.spread(taken, most: Self.watchImages) {
                result.addImage(
                    try ModelImage.jpeg(png: try Data(contentsOf: URL(fileURLWithPath: scene.file))),
                    mimeType: "image/jpeg")
            }
        }
        return result
    }

    /// Up to most items, evenly spaced, with the first and the last.
    static func spread<T>(_ items: [T], most: Int) -> [T] {
        guard items.count > most, most > 1 else { return Array(items.prefix(most)) }
        return (0..<most).map { items[$0 * (items.count - 1) / (most - 1)] }
    }

    private func location(_ arguments: JSONValue) throws -> ToolResult {
        let clear = try arguments["clear"]?.decode(Bool.self) == true
        let action = clear ? "clearLocation" : arguments["waypoints"] != nil ? "locationRoute" : "location"
        let request = try CommandArguments(action, from: arguments, app: false, except: ["clear"])
        let report = try play(PlanRun(steps: [Step(id: action, request.command)]), on: automation(request.device))
        return try .json(report, isError: !report.succeeded)
    }

    private func journal(_ request: JournalArguments) throws -> ToolResult {
        let automation = try automation(request.device)
        guard let session = try automation.session() else {
            return .text("\(automation.device.name) has no session", isError: true)
        }
        if let mark = request.mark {
            let others: [Any?] = [
                request.exportPlan, request.run, request.lastRun, request.marked, request.keepReads, request.since,
                request.lastSteps,
            ]
            guard others.allSatisfy({ $0 == nil }) else {
                return .text("mark goes with no argument other than device", isError: true)
            }
            let seq = try session.journal.mark(mark.edge, mark.name)
            return .text("#\(seq) mark \(mark.edge.rawValue) \(mark.name)")
        }
        let entries = try session.journal.entries()
        let range = try JournalRange(run: request.run, lastRun: request.lastRun ?? false, mark: request.marked)
        guard let path = request.exportPlan else {
            guard range == .all, request.keepReads == nil else {
                return .text("run, lastRun, marked and keepReads go with exportPlan", isError: true)
            }
            return .text(
                JournalExport.summary(
                    entries, since: request.since ?? 0, lastSteps: request.lastSteps ?? JournalExport.defaultLastSteps))
        }
        return .text(
            try JournalExport.writePlan(
                entries, range: range, keepsReads: request.keepReads ?? false, to: URL(fileURLWithPath: path)
            ).joined(separator: "\n"))
    }

    private func screenStep(_ request: CommandArguments) throws -> ToolResult {
        let report = try reportOf(try steps(request), request.device)
        var result = try ToolResult.json(report.compacted(), isError: !report.succeeded)
        if let overlay = report.results.last?.output?.overlay, let png = FileManager.default.contents(atPath: overlay) {
            result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
        }
        return result
    }

    // MARK: - Running

    /// variables over the server's environment.
    private static func values(_ variables: [String: String]?, secrets: [String]?) throws -> [String: String] {
        let values = ProcessInfo.processInfo.environment.merging(variables ?? [:]) { $1 }
        if let missing = secrets?.first(where: { values[$0] == nil }) {
            throw MobileControlError.message("the secret \(missing) has no value from variables or the environment")
        }
        return values
    }

    private func automation(_ device: String?) throws -> Automation {
        try Automation.configured(projectRoot: projectRoot, device: device, team: nil)
    }

    private func steps(_ request: CommandArguments) throws -> [Step] {
        guard let app = request.bundleIdentifier else { return [Step(request.command)] }
        return Plan.steps([request.command], on: app)
    }

    /// Runs steps in the device's session, starting one that lasts until shutdown.
    private func reportOf(_ steps: [Step], _ device: String?) throws -> Report {
        try reportOf(PlanRun(steps: steps), device)
    }

    private func reportOf(_ planned: PlanRun, _ device: String?) throws -> Report {
        let automation = try automation(device)
        try ensureSession(automation)
        return try play(planned, on: automation)
    }

    /// A signal during the run ends the server once the sessions it started stop.
    private func play(_ planned: PlanRun, on automation: Automation) throws -> Report {
        try StopSignals.during(beforeEnding: shutdown) { try automation.run(planned, options: SessionOptions()) }
    }

    /// The device's session, or one started that lasts until shutdown.
    @discardableResult
    private func ensureSession(_ automation: Automation) throws -> SessionRecord {
        try automation.session() ?? start(automation, options: SessionOptions())
    }

    @discardableResult
    private func start(_ automation: Automation, options: SessionOptions) throws -> SessionRecord {
        let record = try automation.launcher.start(on: automation.device, options: options)
        started.append((automation.launcher, record))
        return record
    }

    /// The report as compact JSON, with each screenshot as a scaled JPEG after it.
    private func run(_ steps: [Step], _ device: String?, treeAsText: Bool = true) throws -> ToolResult {
        try result(of: try reportOf(steps, device), treeAsText: treeAsText)
    }

    private func result(of report: Report, treeAsText: Bool = true) throws -> ToolResult {
        var result = try ToolResult.json(treeAsText ? report.compacted() : report, isError: !report.succeeded)
        var screenshots: [String] = []
        for case .artifact(let artifact)? in report.allResults.map(\.output) where artifact.fileExtension == "png" {
            if let path = artifact.path { screenshots.append(path) }
        }
        screenshots += report.allResults.compactMap(\.context?.screenshot)
        for path in screenshots {
            if let png = FileManager.default.contents(atPath: path) {
                result.addImage(try ModelImage.jpeg(png: png), mimeType: "image/jpeg")
            }
        }
        return result
    }

    // MARK: - Schemas

    private static let deviceProperty = string("Device or simulator name or UDID. Defaults to the configured device.")
    private static let bundleProperty = string("The app's bundle identifier.")
    private static let variablesProperty = JSONValue.object([
        "type": .string("object"), "additionalProperties": .object(["type": .string("string")]),
        "description": .string(
            "Values for ${NAME} in the steps' strings, over the server's environment. The journal keeps the names."),
    ])
    private static let secretsProperty = JSONValue.object([
        "type": .string("array"), "items": .object(["type": .string("string")]),
        "description": .string("Names of variables whose values the results and the journal show as ${NAME}."),
    ])
    private static let spaceProperty = JSONValue.object([
        "type": .string("string"), "enum": .array(["points", "pixels", "normalized"].map { .string($0) }),
        "description": .string("What region is in: points (default), pixels of a full screenshot, or normalized."),
    ])

    private static func regionProperty(_ description: String) -> JSONValue {
        .object(["type": .string("object"), "description": .string(description)])
    }

    /// How Apple Vision reads the screen, for see, find, wait_for_screen and watch.
    private static let readingProperties: [String: JSONValue] = [
        "fast": boolean("Favour OCR speed over accuracy."),
        "languages": .object([
            "type": .string("array"), "items": .object(["type": .string("string")]),
            "description": .string("OCR languages, for example en-US."),
        ]),
        "minimumTextHeight": number("The smallest text to read, as a fraction of the height. Defaults to 0.006."),
        "controls": boolean("Rectangle-based control candidates. Defaults to true."),
        "icons": boolean("Add icon candidates, which take seconds more."),
        "objects": boolean("Add regions that stand out as objects, for screens without a tree."),
        "barcodes": boolean("Add QR codes and barcodes, with their payloads as labels."),
    ]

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
