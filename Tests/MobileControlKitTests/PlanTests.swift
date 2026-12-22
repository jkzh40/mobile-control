import Foundation
import MobileControlKit
import XCTest

final class PlanTests: XCTestCase {
    /// An agent fixes a step from the error alone: it names the step and the
    /// missing field, not Foundation's coding key types.
    func testAMissingFieldNamesItsStepAndKey() {
        let json =
            #"{"version": 27, "bundleIdentifier": "a", "commands": [{"action": "pause", "seconds": 1}, {"action": "launch"}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Plan.self, from: Data(json.utf8))) { error in
            XCTAssertEqual((error as? DecodingError)?.explanation, "commands.1: missing bundleIdentifier")
        }
    }

    /// The runner activates instead of launching only when the start step
    /// carries console, and a launch step's console survives the wire.
    func testLaunchConsoleReachesTheStartStepAndNeedsInitialStateLaunch() throws {
        let json = #"""
            {"version": 27, "bundleIdentifier": "a", "initialState": "launch", "launchArguments": ["-x"],
             "launchConsole": true, "commands": []}
            """#
        let plan = try JSONDecoder().decode(Plan.self, from: Data(json.utf8))
        let start = Launch(bundleIdentifier: "a", arguments: ["-x"], console: true)
        XCTAssertEqual(plan.startStep.command, .launch(start))
        let decoded = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(decoded.startStep.command, .launch(start))
        XCTAssertEqual(
            try JSONDecoder().decode(Command.self, from: JSONEncoder().encode(Command.launch(start))), .launch(start))

        let activate = #"{"version": 27, "bundleIdentifier": "a", "launchConsole": true, "commands": []}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Plan.self, from: Data(activate.utf8))) { error in
            XCTAssertEqual(
                (error as? DecodingError)?.explanation, "launchConsole: launchConsole needs initialState launch")
        }
    }

    /// The model learns the actions from this error when it guesses a name.
    func testAnUnknownActionListsTheActions() {
        let json = #"{"version": 27, "bundleIdentifier": "a", "commands": [{"action": "click"}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Plan.self, from: Data(json.utf8))) { error in
            let explanation = (error as? DecodingError)?.explanation ?? ""
            XCTAssertTrue(
                explanation.hasPrefix("commands.0.action: unknown action click: the actions are "), explanation)
            XCTAssertTrue(explanation.contains("doubleTap"), explanation)
        }
    }

    /// Plan files spell these keys. A renamed key would fail every plan that uses it.
    func testAPlanDecodesFromTheKeysItsFilesUse() throws {
        let json = """
            {"version": 27, "bundleIdentifier": "com.example.app", "initialState": "launch",
             "launchArguments": ["-flag"], "waitsForIdle": false, "reportsChanges": true,
             "commands": [
               {"id": "submit", "action": "tap", "selector": {"type": "button", "identifier": "login.submit"}, "timeout": 7},
               {"action": "tap", "selector": {"ref": "e12"}, "reportsChanges": false},
               {"action": "location", "latitude": 30.19, "longitude": -97.66},
               {"action": "drag", "x": 1, "y": 2, "endX": 3, "endY": 4, "space": "normalized", "velocity": 1500},
               {"action": "gesture", "touches": [[{"x": 10, "y": 20, "t": 0}, {"x": 30, "y": 40, "t": 0.5}]]},
               {"action": "pause", "seconds": 2}
             ]}
            """
        let plan = try JSONDecoder().decode(Plan.self, from: Data(json.utf8))

        XCTAssertEqual(
            plan.commands[0],
            Step(
                id: "submit", .tap(ElementQuery(ElementSelector(type: .button, identifier: "login.submit"), timeout: 7))
            ))
        XCTAssertTrue(plan.reportsChanges)
        XCTAssertEqual(plan.commands[1], Step(.tap(ElementQuery(ElementSelector(ref: "e12"))), reportsChanges: false))
        XCTAssertEqual(plan.commands[2].command, .location(try Coordinate(latitude: 30.19, longitude: -97.66)))
        XCTAssertEqual(
            plan.commands[3].command,
            .drag(
                Drag(
                    from: Point(x: 1, y: 2), to: Point(x: 3, y: 4), space: .normalized,
                    velocity: .pointsPerSecond(1500))))
        XCTAssertEqual(
            plan.commands[4].command,
            .gesture(try Gesture(touches: [[TouchSample(x: 10, y: 20, t: 0), TouchSample(x: 30, y: 40, t: 0.5)]])))
        XCTAssertEqual(plan.commands[5].command, .pause(seconds: 2))
    }

    /// The runner decodes what the CLI encodes: a key the encoder spells
    /// differently would lose the field on the device.
    func testEveryCommandSurvivesEncoding() throws {
        var reading = ScreenReading()
        reading.fast = true
        reading.languages = ["en-US"]
        reading.controls = false
        reading.barcodes = true
        var search = ScreenSearch(text: "Go", reference: "/icon.png")
        search.region = Frame(x: 1, y: 2, width: 3, height: 4)
        search.space = .pixels
        search.limit = 2
        search.scaleMax = 2
        search.reading = reading
        var comparison = ScreenComparison(reference: "/slot.png", region: Frame(x: 1, y: 2, width: 3, height: 4))
        comparison.minimumScore = 0.5
        var wait = ScreenWait(text: "Done", gone: true)
        wait.longest = 3
        var assertion = ScreenAssertion(path: "/home.png")
        assertion.mask = [
            .element(ElementSelector(identifier: "clock")), .region(Frame(x: 0, y: 0, width: 1, height: 0.03)),
        ]
        assertion.space = .normalized
        assertion.maximumDifference = 0.01
        assertion.timeout = 2
        var layout = LayoutAssertion()
        layout.ignore = [ElementSelector(type: .button, identifier: "clear")]
        layout.reading.languages = ["de-DE", "en-US"]
        layout.overlay = true
        wait.reading = reading
        let query = ElementQuery(ElementSelector(type: .staticText, label: "General", index: 1), timeout: 3)
        let commands: [Command] = [
            .launch(Launch(bundleIdentifier: "a", arguments: ["-x"], environment: ["K": "V"])),
            .launch(Launch(bundleIdentifier: "a", standIns: ["network"])),
            .activate(bundleIdentifier: "a"), .target(bundleIdentifier: "a"), .terminate, .forceClose,
            .idleWaits(enabled: false), .wait(query), .waitGone(query), .exists(query.selector), .tap(query),
            .doubleTap(query), .press(query, seconds: 2), .type(query, text: "hi"),
            .type(nil, text: "focused"), .type(query, text: "new", clear: true), .type(nil, text: "", clear: true),
            .key(.return), .hideKeyboard, .accessibilityAction(query, name: "Delete"),
            .adjust(query, .value("25 min")), .adjust(query, .position(0.5)),
            .assertTree(.template(try TreeTemplate("application\n button \"General\"")), timeout: 2),
            .assertTree(.path("/settings.template"), timeout: 0),
            .swipe(.left, on: query.selector), .scrollTo(query.selector, direction: .down, maxSwipes: 3),
            .tapAt(Point(x: 0.5, y: 0.5), space: .normalized),
            .elementAt(Point(x: 10, y: 20), space: .pixels),
            .drag(Drag(from: Point(x: 1, y: 1), to: Point(x: 9, y: 9), velocity: .slow, holdSeconds: 0.3)),
            .gesture(
                try Gesture(
                    space: .normalized, touches: [[TouchSample(x: 0, y: 0, t: 0), TouchSample(x: 1, y: 1, t: 1)]])),
            .pause(seconds: 1), .button(.home), .button(.volumeUp),
            .alert(button: "Allow", timeout: 2),
            .permission(try PermissionChange(service: .locationAlways, access: .grant, bundleIdentifier: "a")),
            .permission(try PermissionChange(service: .all, access: .reset, bundleIdentifier: nil)),
            .push(bundleIdentifier: "a", .payload(["aps": .object(["alert": .string("Hi"), "badge": .number(2)])])),
            .push(bundleIdentifier: "a", .path("/push.json")),
            .statusBar(StatusBarOverride(time: "9:41", batteryLevel: 100, batteryState: .charged, wifiBars: 3)),
            .statusBar(nil), .clipboard("copied"), .clipboard(nil), .biometric(.enroll), .biometric(.fail),
            .resetKeychain, .addMedia(paths: ["/a.jpg", "/b.vcf"]), .contentSize(.accessibilityExtraExtraExtraLarge),
            .increaseContrast(enabled: true), .networkRecording(enabled: true), .har(bundleIdentifier: nil),
            .har(bundleIdentifier: "a"),
            .clock(ClockChange(zone: "Europe/Stockholm", now: "2027-03-28T01:59:50", rate: 0)),
            .clock(ClockChange(bundleIdentifier: "a", reset: true, shift: "+1d")),
            .deviceState(DeviceStateChange(reset: true, lowPowerMode: true, thermalState: .serious)),
            .deviceState(DeviceStateChange(batteryLevel: 12, batteryState: .charging, memoryWarning: true)),
            .openURL(URL(string: "https://example.com/a?b=1")!),
            .siri(text: "What time is it"), .appearance(.dark), .show(.controlCenter), .screenshot, .describe,
            .tree(maxDepth: 4), .tree(maxDepth: nil, actions: true), .audit,
            .tap(ElementQuery(ElementSelector(ref: "e3"), timeout: 2)), .waitStable(quietSeconds: 0.2, timeout: 3),
            .orientation(.landscapeLeft), .location(try Coordinate(latitude: -33.9, longitude: 151.2)),
            .locationRoute(
                try LocationRoute(
                    waypoints: [try Coordinate(latitude: 1, longitude: 2), try Coordinate(latitude: 3, longitude: 4)],
                    speed: 20, updates: .distance(50))),
            .clearLocation, .install(path: "/a.app"), .uninstall(bundleIdentifier: "a"),
            .resetApp(bundleIdentifier: "a", path: nil), .resetApp(bundleIdentifier: "a", path: "/a.ipa"),
            .see(reading, overlay: true), .find(search), .compare(comparison), .waitScreen(wait),
            .assertScreen(assertion), .assertLayout(layout), .assertLayout(LayoutAssertion()),
        ]
        for command in commands {
            let step = Step(id: command.action, command, reportsChanges: true)
            XCTAssertEqual(try JSONDecoder().decode(Step.self, from: JSONEncoder().encode(step)), step)
        }
    }

    /// A plan's screen steps take the decoder's defaults, and their reference
    /// images, installed apps and media resolve against the plan's directory.
    func testScreenStepsDecodeWithDefaultsAndReferencesFromThePlansDirectory() throws {
        let json = """
            {"version": 27, "bundleIdentifier": "a", "commands": [
              {"action": "see", "icons": true},
              {"action": "find", "reference": "icons/play.png", "region": {"x": 0, "y": 0, "width": 10, "height": 10}},
              {"action": "compare", "reference": "/abs/slot.png", "region": {"x": 0, "y": 0, "width": 4, "height": 4}},
              {"action": "waitScreen", "text": "Ready"},
              {"action": "install", "path": "builds/a.app"},
              {"action": "addMedia", "paths": ["media/a.jpg", "/abs/b.mov"]},
              {"action": "assertScreen", "path": "baselines/home.png", "mask": [{"selector": {"identifier": "clock"}}]}
            ]}
            """
        let plan = try JSONDecoder().decode(Plan.self, from: Data(json.utf8))
            .resolvingReferences(relativeTo: URL(fileURLWithPath: "/plans"))

        var reading = ScreenReading()
        reading.icons = true
        var search = ScreenSearch(reference: "/plans/icons/play.png")
        search.region = Frame(x: 0, y: 0, width: 10, height: 10)
        var baseline = ScreenAssertion(path: "/plans/baselines/home.png")
        baseline.mask = [.element(ElementSelector(identifier: "clock"))]
        XCTAssertEqual(
            plan.commands.map(\.command),
            [
                .see(reading, overlay: false), .find(search),
                .compare(ScreenComparison(reference: "/abs/slot.png", region: Frame(x: 0, y: 0, width: 4, height: 4))),
                .waitScreen(ScreenWait(text: "Ready")), .install(path: "/plans/builds/a.app"),
                .addMedia(paths: ["/plans/media/a.jpg", "/abs/b.mov"]),
                .assertScreen(baseline),
            ])
        for json in [
            #"{"action": "find", "text": "Go", "minimumScroe": 0.5}"#, #"{"action": "see", "selector": {"ref": "e1"}}"#,
            #"{"action": "waitScreen", "gone": true}"#, #"{"action": "find", "limit": 3}"#,
            #"{"action": "assertScreen", "path": "a.png", "mask": [{"selector": {"text": "9:41"}}]}"#,
            #"{"action": "assertScreen", "path": "a.png", "mask": [{"region": {"x": 0, "y": 0, "width": 1, "height": 1}, "selector": {"identifier": "a"}}]}"#,
            #"{"action": "assertScreen", "path": "a.png", "maximumDifference": 2}"#,
            #"{"action": "keychain", "reset": false}"#, #"{"action": "addMedia", "paths": []}"#,
            #"{"action": "contentSize", "size": "huge"}"#,
            #"{"action": "assertLayout", "icons": true}"#,
            #"{"action": "assertLayout", "ignore": [{"text": "Cancel"}]}"#,
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(json.utf8)), json)
        }
    }

    func testAnOpenURLNeedsAScheme() {
        XCTAssertThrowsError(
            try JSONDecoder().decode(Command.self, from: Data(#"{"action": "openURL", "url": "example.com"}"#.utf8)))
    }

    func testAGestureRejectsWhatXCTestCannotPlay() {
        let press = TouchSample(x: 0, y: 0, t: 1)
        XCTAssertThrowsError(try Gesture(touches: [[press]]))
        XCTAssertThrowsError(try Gesture(touches: [[press, TouchSample(x: 1, y: 1, t: 0.5)]]))
        XCTAssertThrowsError(try Gesture(space: .pixels, touches: [[press, press]]))
        XCTAssertThrowsError(try Gesture(touches: []))
    }

    func testStepsStartTheAppSetIdleWaitsAndNameTheRest() throws {
        let plan = Plan(
            bundleIdentifier: "com.example.app", initialState: .launch, launchArguments: ["-x"], waitsForIdle: false,
            reportsChanges: true, failureContext: .tree,
            commands: [
                Step(.screenshot), Step(id: "mine", .button(.home), reportsChanges: false, failureContext: .screenshot),
            ])

        XCTAssertEqual(
            plan.steps,
            [
                Step(
                    id: "launch", .launch(Launch(bundleIdentifier: "com.example.app", arguments: ["-x"])),
                    isPrologue: true),
                Step(id: "idle-waits", .idleWaits(enabled: false), isPrologue: true),
                Step(id: "1-screenshot", .screenshot, reportsChanges: true, failureContext: .tree),
                Step(id: "mine", .button(.home), reportsChanges: false, failureContext: .screenshot),
            ])
    }

    /// The runner keeps idle waits off between runs, so a plan that does not
    /// turn them off turns them on.
    func testAPlanThatWaitsForIdleTurnsIdleWaitsOn() {
        XCTAssertEqual(
            Plan(bundleIdentifier: "a", initialState: .none, commands: []).steps,
            [
                Step(id: "target", .target(bundleIdentifier: "a"), isPrologue: true),
                Step(id: "idle-waits", .idleWaits(enabled: true), isPrologue: true),
            ])
    }

    func testAnUnknownActionOrVersionFailsToDecode() {
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(#"{"action": "fly"}"#.utf8)))
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                Step.self, from: Data(#"{"action": "tap", "selector": {"ref": "e1", "label": "OK"}}"#.utf8)))
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                Step.self, from: Data(#"{"action": "location", "latitude": 91, "longitude": 0}"#.utf8)))
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                Plan.self, from: Data(#"{"version": 2, "bundleIdentifier": "a", "commands": []}"#.utf8)))
    }

    /// A misspelled key would otherwise fall back to a default: a tap on the
    /// app's first element, or an app left running instead of launched.
    func testAMisspelledKeyFailsAtEachLevel() {
        let plan = #"{"version": 27, "bundleIdentifier": "a", "commands": [], "initalState": "launch"}"#
        let step = #"{"action": "tap", "selector": {"identifier": "x"}, "timout": 30}"#
        let selector = #"{"action": "tap", "selector": {"identifer": "x"}}"#
        let foreign = #"{"action": "screenshot", "selector": {"identifier": "x"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Plan.self, from: Data(plan.utf8)))
        for json in [step, selector, foreign] {
            XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(json.utf8)), json)
        }
    }

    /// adjust sets a picker wheel or a slider, so it takes one target, and a
    /// slider's position lies from 0 to 1.
    func testAnAdjustTakesAValueOrAPositionInRange() {
        let selector = #""action": "adjust", "selector": {"type": "slider"}"#
        for fields in ["", #", "value": "1", "position": 0.5"#, #", "position": 1.5"#] {
            let json = "{" + selector + fields + "}"
            XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(json.utf8)), json)
        }
    }

    func testASelectorThatNamesNoElementFailsToDecode() {
        for selector in ["{}", #"{"type": "any", "index": 2}"#] {
            let json = #"{"action": "tap", "selector": "# + selector + "}"
            XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(json.utf8)), selector)
        }
    }

    /// A swipe goes through XCTest, whose touch the runner does not stamp.
    func testOnlyAStampedTouchIsMeasured() throws {
        let tap = #"{"action": "tap", "selector": {"label": "x"}, "maximumResponse": 0.25}"#
        let decoded = try JSONDecoder().decode(Step.self, from: Data(tap.utf8))
        XCTAssertTrue(decoded.measures)
        let numbered = Plan(bundleIdentifier: "a", commands: [decoded]).commandSteps[0]
        XCTAssertEqual(numbered.maximumResponse, 0.25)
        let swipe = #"{"action": "swipe", "direction": "up", "measure": true}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(swipe.utf8)))
    }

    /// A repeated type would type twice.
    func testARetryOnAnActionThatCouldActTwiceFailsToDecode() throws {
        let wait = #"{"action": "wait", "selector": {"label": "x"}, "retry": {"times": 2}}"#
        XCTAssertEqual(try JSONDecoder().decode(Step.self, from: Data(wait.utf8)).retry, Retry(times: 2))
        let type = #"{"action": "type", "text": "a", "retry": {"times": 2}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(type.utf8)))
        let unchanged = #"{"action": "wait", "selector": {"label": "x"}, "retry": {"times": 2, "whenUnchanged": true}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(unchanged.utf8)))
    }

    /// The screenshot of a plan's step resolves against the plan's directory,
    /// and a step that acts at no coordinate takes none.
    func testAScreenshotGoesWithCoordinatesAndResolvesFromThePlansDirectory() throws {
        let json = """
            {"version": 27, "bundleIdentifier": "a", "commands": [
              {"action": "tapAt", "x": 1, "y": 2, "screenshot": "shots/home.png"}
            ]}
            """
        let plan = try JSONDecoder().decode(Plan.self, from: Data(json.utf8))
            .resolvingReferences(relativeTo: URL(fileURLWithPath: "/plans"))
        XCTAssertEqual(plan.commandSteps.first?.screenshot, "/plans/shots/home.png")
        let tap = #"{"action": "tap", "selector": {"label": "x"}, "screenshot": "a.png"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(tap.utf8)))
    }

    func testANegativeTimeoutFailsToDecode() {
        let json = #"{"action": "wait", "selector": {"label": "x"}, "timeout": -5}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(json.utf8)))
    }

    /// Only a type step that clears may leave out its text, to just empty the field.
    func testATypeStepLeavesOutItsTextOnlyWhenItClears() throws {
        let clear = #"{"action": "type", "clear": true}"#
        XCTAssertEqual(
            try JSONDecoder().decode(Step.self, from: Data(clear.utf8)).command, .type(nil, text: "", clear: true))
        let append = #"{"action": "type", "clear": false}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(append.utf8)))
    }

    func testTwoStepsWithOneIdFailToDecode() {
        for (initialState, ids) in [("activate", ["x", "x"]), ("launch", ["launch"])] {
            let commands = ids.map { #"{"id": "\#($0)", "action": "screenshot"}"# }.joined(separator: ",")
            let json = #"""
                {"version": 27, "bundleIdentifier": "a", "initialState": "\#(initialState)", "commands": [\#(commands)]}
                """#
            XCTAssertThrowsError(try JSONDecoder().decode(Plan.self, from: Data(json.utf8)), json)
        }
    }

    /// URL percent-encodes the braces of a variable in a url, and a name
    /// without a value is left for a later fill.
    func testAVariableFillsAURLAndLeavesANameWithoutAValue() throws {
        let url = Step(id: "open", .openURL(URL(string: "myapp://item/${ID}")!))
        let text = Step(id: "name", .type(nil, text: "${FIRST} ${LAST}"))

        XCTAssertEqual(try PlanVariables.names(in: url), ["ID"])
        XCTAssertEqual(
            try PlanVariables.fill(url, from: ["ID": "42"]).command, .openURL(URL(string: "myapp://item/42")!))
        XCTAssertEqual(try PlanVariables.fill(text, from: ["FIRST": "Ada"]).command, .type(nil, text: "Ada ${LAST}"))
    }

    /// Results and files are named by id, so a finally step's id must not
    /// repeat a command's.
    func testAFinallyStepWithACommandsIdFailsToDecode() {
        let clash = #"""
            {"version": 27, "bundleIdentifier": "a", "commands": [{"id": "undo", "action": "clearLocation"}],
             "finally": [{"id": "undo", "action": "clearLocation"}]}
            """#
        XCTAssertThrowsError(try JSONDecoder().decode(Plan.self, from: Data(clash.utf8)))
    }

    /// Each device of a plan gets its own prologue before the commands, and
    /// a step that names no device, or one the plan lacks, fails to decode:
    /// the run could not tell where it plays.
    func testAPlanWithDevicesStartsEachAndEveryStepNamesOne() throws {
        func plan(_ commands: String, devices: String = #"{"sender": "iPad", "receiver": "iPhone"}"#) throws -> Plan {
            let json = #"{"version": 27, "bundleIdentifier": "a", "devices": \#(devices), "commands": [\#(commands)]}"#
            return try JSONDecoder().decode(Plan.self, from: Data(json.utf8))
        }

        let decoded = try plan(#"{"action": "pause", "seconds": 1, "device": "sender"}"#)

        XCTAssertEqual(
            decoded.steps.map { "\($0.device ?? "-") \($0.id ?? "")" },
            [
                "receiver receiver/activate", "receiver receiver/idle-waits", "sender sender/activate",
                "sender sender/idle-waits", "sender 1-pause",
            ])
        XCTAssertEqual(try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(decoded)), decoded)
        for (commands, devices, explanation) in [
            (#"{"action": "pause", "seconds": 1}"#, nil, "pause names no device"),
            (#"{"action": "pause", "seconds": 1, "device": "watch"}"#, nil, "the device watch, which is not one of"),
            (#"{"action": "pause", "seconds": 1, "device": "sender"}"#, "{}", "but the plan has no devices"),
        ] {
            XCTAssertThrowsError(try plan(commands, devices: devices ?? #"{"sender": "iPad", "receiver": "iPhone"}"#)) {
                let message = ($0 as? DecodingError)?.explanation ?? ""
                XCTAssertTrue(message.contains(explanation), message)
            }
        }
    }

    func testLineFramingKeepsAPartialLineForLater() throws {
        var buffer = try LineFraming.encode(Request(token: "t", .ping))
        buffer.append(Data(#"{"tok"#.utf8))

        let lines = LineFraming.takeLines(from: &buffer)

        XCTAssertEqual(try lines.map { try JSONDecoder().decode(Request.self, from: $0) }, [Request(token: "t", .ping)])
        XCTAssertEqual(buffer, Data(#"{"tok"#.utf8))
    }
}

final class ExampleTests: XCTestCase {
    /// The docs point at these files. A change to the plan or matrix format
    /// that they do not follow fails here.
    func testEveryExamplePlanDecodes() throws {
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Examples").standardizedFileURL
        let all = try XCTUnwrap(FileManager.default.enumerator(at: examples, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
        let matrices = all.filter {
            $0.pathExtension == "json" && $0.deletingLastPathComponent().lastPathComponent == "matrices"
        }
        let files = all.filter { $0.pathExtension == "json" && !matrices.contains($0) }
        XCTAssertFalse(files.isEmpty)
        XCTAssertFalse(matrices.isEmpty)
        for file in files {
            XCTAssertNoThrow(try JSONDecoder().decode(Plan.self, from: Data(contentsOf: file)), file.lastPathComponent)
        }
        for file in matrices {
            XCTAssertNoThrow(
                try JSONDecoder().decode(Matrix.self, from: Data(contentsOf: file)), file.lastPathComponent)
        }
        let plans = files.compactMap { try? JSONDecoder().decode(Plan.self, from: Data(contentsOf: $0)) }
        for case .addMedia(let paths) in plans.flatMap({ $0.commands + $0.finally }).map(\.command) {
            for path in paths {
                XCTAssertTrue(FileManager.default.fileExists(atPath: examples.appending(path: path).path), path)
            }
        }
        for file in all where file.pathExtension == "template" {
            XCTAssertNoThrow(try TreeTemplate(String(contentsOf: file, encoding: .utf8)), file.lastPathComponent)
        }
    }
}

final class ScreenSelectorTests: XCTestCase {
    private func command(_ json: String) throws -> Command {
        try JSONDecoder().decode(Command.self, from: Data(json.utf8))
    }

    func testAScreenSelectorDecodesAndExcludesTheTreesFields() throws {
        let tap = try command(
            #"{"action": "tap", "selector": {"text": "Continue", "minimumScore": 0.9, "index": 1}}"#)
        var target = ScreenTarget(text: "Continue")
        target.minimumScore = 0.9
        XCTAssertEqual(tap, .tap(ElementQuery(ElementSelector(screen: target, index: 1))))
        XCTAssertEqual(try command(String(decoding: try JSONEncoder().encode(tap), as: UTF8.self)), tap)
        for json in [
            #"{"action": "tap", "selector": {"text": "Continue", "type": "button"}}"#,
            #"{"action": "tap", "selector": {"image": "a.png", "identifier": "play"}}"#,
            #"{"action": "tap", "selector": {"text": "Continue", "image": "a.png"}}"#,
            #"{"action": "tap", "selector": {"type": "button", "minimumScore": 0.9}}"#,
            #"{"action": "type", "selector": {"text": "Name"}, "text": "a"}"#,
        ] {
            XCTAssertThrowsError(try command(json), json)
        }
    }
}
