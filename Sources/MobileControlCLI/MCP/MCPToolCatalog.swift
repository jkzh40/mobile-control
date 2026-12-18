import Foundation
import MobileControlKit

/// What the MCP server tells a client: how to use the tools, and each
/// tool's name, description and input schema.
enum MCPToolCatalog {
    /// How to use the tools, once, for the client: Pi returns it from
    /// describeNamespace and lists its first line for the server.
    static let instructions = """
        Drives installed iPhone and iPad apps on devices and simulators through an XCUITest runner.
        1. Call tree to read the screen. Each line starts with a ref such as e12.
        2. Act with run_steps, with {"ref": "e12"} as the selector. A ref names exactly the element the tree showed.
        3. Read each action's changes instead of calling tree again. An action that opens a screen returns its \
        tree in changes.screen. Call tree when lines were omitted, or changes.settled is false and \
        changes.unsettled shows a load: an activity indicator, or elements that came and went. An element \
        that moves for good, such as a map's position, needs no tree. An action \
        whose screen changed where its changes do not explain it, such as a pinch on a chart, returns \
        pixels and a JPEG of the region: read it instead of taking a screenshot.
        4. Check status, appExited, crash and logErrors in every result.
        5. Take a screenshot only for what the tree does not show, and crop it with ref or region. A tapAt, drag \
        or gesture whose coordinates came from a screenshot takes its path as "screenshot", so that it does not \
        act where the screen has moved since.
        6. Wait with waitStable or wait, not pause.
        7. Where the tree misses a screen, such as a game or a map, read it with see, and act and wait \
        with a selector of text or an image: {"text": "Play"}, which finds it on a screenshot.
        8. Call journal for a summary of the session, with since set to the last call's next for what is new.
        9. To replay a flow, call journal with mark {"start": name} before it and {"stop": name} after it, then \
        with exportPlan and marked. Replay it with run_plan.
        10. When a step fails or the app crashes, call report for a bug bundle with a replayable plan.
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
            Run steps on an app until one fails. A step is {"action": ..., fields}. An unknown \
            field fails, listing the valid ones.
            A result has status, appState, output, and for an action changes (added, changed, moved, \
            removed). appExited, crash and logErrors report crashes and new log errors. A \
            failed step has context: the interactive tree and elements near its selector.
            Any step takes id, optional and retry.
            Selector: {"ref": "e12"} from tree, or {type, identifier, label, value, index}, each exact, with \
            identifierPrefix, labelContains and valueContains (ignoring case), labelMatches and valueMatches (a \
            whole-text regex), and within (an ancestor). Where the tree misses a screen, tap, \
            doubleTap, press, wait, waitGone and exists take {"text": ...} or {"image": path}, with minimumScore 0.8, \
            region, space and index, on a screenshot.
            Element: tap, doubleTap, wait, waitGone (selector, timeout 5). exists (selector). press (also seconds 1). \
            accessibilityAction (also name, from tree with actions). adjust (also pickerWheel value, or \
            slider position 0 to 1). type (text, and selector with timeout 5 or none \
            for the focused field; clear: true empties it first, text optional). assert \
            (selector, timeout 0, and exists, value, label, valueContains, labelContains, enabled, selected, hittable \
            or count) fails with actual values. assertTree (template or path, timeout 0; lines \
            as tree with template prints) names the first unmatched line.
            Touch: key (key: return, delete, tab or space). hideKeyboard (iPad only). swipe (direction up, down, left \
            or right, optional selector). scrollTo (selector, direction up, maxSwipes 10) swipes \
            to it and returns its ref. tapAt (x, y). drag (x, y, endX, endY, \
            velocity slow, default, fast (default) or points/s, pressSeconds, holdSeconds). gesture \
            (touches: [{x, y, t}] per finger). On these three, "screenshot" names the coordinates' screenshot, \
            failing if it changed there. space: points (default), \
            normalized 0 to 1, or pixels of a full screenshot (not for gesture).
            Wait: waitStable (quiet 0.3, timeout 5). pause (seconds).
            Device: orientation (orientation). location (latitude, longitude). locationRoute (waypoints \
            [{latitude, longitude}], speed in m/s, interval in s or distance in m). clearLocation.
            System, over the front app: button (button: home, volumeUp, volumeDown, action or camera). \
            openURL (url). siri (text). appearance (appearance: light or dark). show (surface: appSwitcher, \
            notificationCenter, controlCenter or spotlight), then read com.apple.springboard with \
            initialState none. alert (button, timeout 5) on the front alert.
            Simulator only: permission (service, access grant, revoke or reset, bundleIdentifier). push \
            (bundleIdentifier, payload with aps, or path). statusBar (time, batteryLevel, batteryState, wifiBars, \
            cellularBars, operatorName, or clear true). clipboard (text, or none to read). biometric (event: \
            enroll, unenroll, or match or fail the shown prompt). keychain (reset true). \
            addMedia (paths). contentSize (size). increaseContrast (enabled). Undo both in finally. \
            networkRecording (enabled). har (bundleIdentifier) saves a .har. clock (zone, now, shift +1d, rate, \
            reset, bundleIdentifier) needs standIns ["clock"]. deviceState (reset, lowPowerMode, thermalState, \
            memoryWarning, batteryLevel, batteryState: standIns ["battery"]).
            App: launch (bundleIdentifier, arguments, environment, standIns). activate, target, uninstall (bundleIdentifier). \
            terminate. forceClose (card swipe). idleWaits (enabled). install (.app or .ipa path). \
            resetApp (bundleIdentifier, \
            path on a device) reinstalls it.
            Read: screenshot. tree (maxDepth, actions). elementAt (x, y, space). describe. audit. \
            see, find, compare and waitScreen take their tools' fields. assertScreen (path, mask [{selector} or \
            {region}], maximumDifference 0.001, timeout 0) matches the screen to a baseline PNG, written if missing. \
            assertLayout (ignore [selector]) fails on truncated text, overlaps and off-screen controls.
            Plan: runPlan (path, variables) plays another plan's start step and commands here. ${NAME} in a \
            string comes from variables or the server's environment.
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
                "launchConsole": boolean(
                    "True relaunches the app from the Mac with its standard output and standard error going to "
                        + "logs/<bundleIdentifier>.console in the session directory. initialState is launch or absent. "
                        + "Each result's "
                        + "console lists the lines written since the step before. A launch step takes console: true. A run with secrets cannot use either."
                ),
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
                "trace": string(
                    "An Instruments template, such as Time Profiler: xctrace records the app on a device, which must be "
                        + "development-signed, as run --trace does. The report's trace names the trace."),
                "steps": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"), "required": .array([.string("action")]),
                        "description": .string("A step: its action and that action's fields."),
                        "properties": .object([
                            "action": .object([
                                "type": .string("string"), "enum": .array(Command.actions.sorted().map { .string($0) }),
                            ]), "id": string("Names the result."),
                            "optional": boolean("True reports a failure as skipped and goes on."),
                            "orientation": .object([
                                "type": .string("string"),
                                "enum": .array(DeviceOrientation.allCases.map { .string($0.rawValue) }),
                            ]),
                            "size": .object([
                                "type": .string("string"),
                                "enum": .array(ContentSize.allCases.map { .string($0.rawValue) }),
                                "description": .string("contentSize's category. large is the default."),
                            ]),
                            "measure": boolean(
                                "True on a tap, doubleTap, press, tapAt or gesture reports measurement: response and "
                                    + "settled, seconds from the touch to the screen's first change and to its rest."),
                            "maximumResponse": number(
                                "Fails a measured step whose response is slower, in seconds. Implies measure."),
                            "retry": .object([
                                "type": .string("object"),
                                "description": .string(
                                    "{\"times\", \"delay\" 0.5} replays a failed step whose action did not run, for "
                                        + "reads, tap, doubleTap and press. \"whenUnchanged\": true also replays a tap, "
                                        + "doubleTap or press that ran and changed nothing."),
                            ]),
                        ]),
                    ]),
                ]),
            ], required: ["bundleIdentifier", "steps"]),
        tool(
            "run_plan",
            """
            Run a plan file, such as a saved login flow, in the device's session, as the CLI's run does. Returns \
            succeeded, the count of steps played with the finally steps, the first failed step with its error and \
            context, and the last command's changes and hint. \
            The full report stays in report.json in the run's directory, whose path the reply gives. A plan with \
            devices runs in a session on each, its steps in order across them, without device.
            """,
            [
                "device": deviceProperty,
                "path": string("The plan file: absolute, or relative to the server's working directory."),
                "variables": variablesProperty,
                "secrets": secretsProperty,
                "verbose": boolean("Return every step's result, as run_steps does."),
                "updateBaselines": boolean(
                    "Rewrite each assertScreen baseline that differs, as run --update-baselines does."),
                "measure": boolean(
                    "Measure the screen's response to each tap, doubleTap, press, tapAt and gesture, as run "
                        + "--measure does."),
                "screenshotEach": boolean(
                    "Capture the screenshot and the tree after each step, for diff_runs, as run --screenshot-each "
                        + "does."),
            ], required: ["path"]),
        tool(
            "diff_runs",
            """
            Compare two run directories of one plan played with screenshotEach, such as the base build's and \
            the change's, as the CLI's diff does. Steps match by id. A step changed when its tree gained, lost \
            or changed an element, matched by identifier, then by type and label, or when more of its screenshot \
            than maximumDifference differs outside the masks. Writes both screenshots and the diff image of each \
            changed step, and diff.md for a pull request comment, into output. Returns the changed steps with \
            their tree changes and pixel shares, and the steps only one run has.
            """,
            [
                "a": string("Run A's directory, as run_plan's report gives it."),
                "b": string("Run B's directory."),
                "output": string("An empty or new directory to write. Defaults to diff in the working directory."),
                "mask": .object([
                    "type": .string("array"), "items": .object(["type": .string("object")]),
                    "description": .string(
                        "Parts of the screen to leave out, as assertScreen's masks: {selector} or {region}."),
                ]),
                "space": string("points, pixels or normalized: what the masks' regions are in. Defaults to points."),
                "maximumDifference": number(
                    "The share of a screenshot's pixels that may differ, from 0 to 1. Defaults to 0.001."),
                "frameTolerance": integer("Points a frame may move or resize without a change. Defaults to 2."),
            ], required: ["a", "b"], readOnly: true),
        tool(
            "crawl",
            """
            Walk an app's screens breadth first from its launch, as the CLI's crawl does: tap each button, link, \
            cell, tab and menu item a screen shows, and type into a field that variables names by its identifier, \
            label or placeholder. On each new screen it saves a screenshot, runs the accessibility audit and keeps \
            the log errors. It writes graph.json with the screens, the edges and their findings, and a plan per \
            screen that reaches it, into output. It never taps what the default deny pattern or deny matches: \
            delete, sign out, reset, purchase and the like. It takes minutes: bound it with maxScreens, maxDepth \
            and seconds. Returns counts of screens, edges, crashes, screens with audit issues and with log errors.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "deny": string("A regular expression of labels and identifiers never to tap, besides the default."),
                "maxScreens": integer("Stop once the crawl has found this many screens. Defaults to 30."),
                "maxDepth": integer("Walk no further than this many actions from the first screen. Defaults to 3."),
                "seconds": number("Stop after this many seconds. Defaults to 600."),
                "variables": .object([
                    "type": .string("object"), "additionalProperties": .object(["type": .string("string")]),
                    "description": .string("Text to type, by a field's identifier, label or placeholder."),
                ]),
                "output": string(
                    "The directory to write into, relative to the server's working directory. Defaults to crawl."),
                "checkPlans": boolean(
                    "Replay each screen's plan after the crawl, and check that it ends on the screen."),
            ], required: ["bundleIdentifier"]),
        tool(
            "deep_links",
            """
            Open each of an app's deep links as the CLI's deep-links does: terminate the app, open the URL as the \
            system does, wait for the screen to settle, screenshot it, and with the app in front read its titles \
            and run the accessibility audit. Returns each link's apps in front, crash, titles, audit issues, log \
            errors and findings, such as Safari in front for a universal link whose domain's association is not \
            set up. It writes report.json and screens/NN.png into output. With fromApp instead of urls, it opens \
            nothing and returns a built app's URL schemes and associated domains, as a starting list of links.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "urls": .object([
                    "type": .string("array"), "items": .object(["type": .string("string")]),
                    "description": .string("The URLs to open, each with its scheme."),
                ]),
                "fromApp": string("A built .app on the Mac, relative to the server's working directory."),
                "output": string(
                    "The directory to write into, relative to the server's working directory. Defaults to deep-links."),
            ]),
        tool(
            "screenshot",
            """
            Capture the screen as a JPEG, 1024 px on the long edge unless maxSize says otherwise. Crop it to a ref \
            or a region. Use it for what tree does not show: images, colour, rendered content. The full PNG stays \
            in the session directory, and the reply names it as screenshot. The reply also gives the JPEG's width \
            and height in pixels, the screen's size in points, and origin and pointsPerPixel. The JPEG's pixel (px, \
            py) is at the point (origin.x + px × pointsPerPixel, origin.y + py × pointsPerPixel). Convert with \
            them before tapAt in points, or find the element with element_at. Of an uncropped JPEG, px / width and \
            py / height are normalized coordinates.
            """,
            [
                "device": deviceProperty,
                "bundleIdentifier": string(
                    "The app to bring forward first, and whose tree ref belongs to. Without it, the screenshot shows "
                        + "whichever app is in front."),
                "maxSize": integer("The long edge in pixels. 0 keeps the full size."),
                "ref": string("Crop to this element of a tree. Needs bundleIdentifier."),
                "region": .object([
                    "type": .string("object"),
                    "description": .string("Crop to this region in points: {x, y, width, height}."),
                ]),
            ], readOnly: true),
        tool(
            "tree",
            """
            Read the app's accessibility tree as text, one line per element: ref, type, "label", #identifier, \
            ="value", @x,y,widthxheight in points, then disabled or selected, and with actions, actions= and the \
            element's accessibility actions. Pass a ref to run_steps as {"ref": "e12"}. A ref names its element for \
            the whole session.
            """,
            [
                "device": deviceProperty, "bundleIdentifier": bundleProperty,
                "maxDepth": integer("The deepest level to include."),
                "interactive": boolean("Only elements that take input: buttons, fields, switches, cells."),
                "root": string("The ref of the element whose subtree to return."),
                "maxElements": integer("The most elements to return."),
                "actions": boolean(
                    "Read each element's accessibility actions, such as a row's Delete, which the "
                        + "accessibilityAction step performs. Costs 2 to 3 ms an element."),
                "format": .object([
                    "type": .string("string"), "enum": .array([.string("text"), .string("json")]),
                    "description": .string("json returns every element with all its attributes, many times larger."),
                ]),
                "template": boolean(
                    "Return the lines as an assertTree step's template: without refs and frames, with whole texts."),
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
            Summarize the device's session: failures, crashes, marks, notes, runs, the most frequent log errors and \
            the last steps. Each entry shows its sequence number, and the summary ends with next, the cursor for since. \
            exportPlan writes the steps whose action ran as a plan that replays them, without read-only steps and \
            prologue steps that repeat the app's state. run, lastRun or marked limits it to one run or mark. \
            mark starts or stops a named range of the journal, and does nothing else. note adds a note at the \
            current time, and does nothing else.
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
                "note": string("A note's text: why this moment matters. Plans exported from the journal leave it out."),
            ]),
        tool(
            "report",
            """
            Write a bug report of the session's last failed step or crash, or of the one run, lastRun or seq names, \
            into report-<seq> in the session directory. It holds repro.json, the plan that replays the steps from \
            the app's last launch to the failure, clip.mp4 from the recording that ran then, the screen and tree \
            after the failure, the crash report, log-errors.txt, and report.md to paste into an issue. Returns \
            the files, and what the report has none of and why.
            """,
            [
                "device": deviceProperty, "run": string("Report the first failure of this run."),
                "lastRun": boolean("Report the first failure of the last run."),
                "seq": integer("Report the failed step at this sequence number."),
                "seconds": number(
                    "Seconds before the failure that the clip, log errors and notes cover. Defaults to 10."),
                "output": string(
                    "An empty or new directory to write. Defaults to report-<seq> in the session directory."),
            ]),
    ]

    private static let deviceProperty = string(deviceHelp)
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
