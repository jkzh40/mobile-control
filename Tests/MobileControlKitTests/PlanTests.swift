import Foundation
import MobileControlKit
import XCTest

final class PlanTests: XCTestCase {
    /// Plan files spell these keys. A renamed key would fail every plan that uses it.
    func testAPlanDecodesFromTheKeysItsFilesUse() throws {
        let json = """
            {"version": 2, "bundleIdentifier": "com.example.app", "initialState": "launch",
             "launchArguments": ["-flag"], "waitsForIdle": false,
             "commands": [
               {"id": "submit", "action": "tap", "selector": {"type": "button", "identifier": "login.submit"}, "timeout": 7},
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
        XCTAssertEqual(
            plan.commands[1].command,
            .drag(
                Drag(
                    from: Point(x: 1, y: 2), to: Point(x: 3, y: 4), space: .normalized,
                    velocity: .pointsPerSecond(1500))))
        XCTAssertEqual(
            plan.commands[2].command,
            .gesture(try Gesture(touches: [[TouchSample(x: 10, y: 20, t: 0), TouchSample(x: 30, y: 40, t: 0.5)]])))
        XCTAssertEqual(plan.commands[3].command, .pause(seconds: 2))
    }

    /// The runner decodes what the CLI encodes: a key the encoder spells
    /// differently would lose the field on the device.
    func testEveryCommandSurvivesEncoding() throws {
        let query = ElementQuery(ElementSelector(type: .staticText, label: "General", index: 1), timeout: 3)
        let commands: [Command] = [
            .launch(Launch(bundleIdentifier: "a", arguments: ["-x"], environment: ["K": "V"])),
            .activate(bundleIdentifier: "a"), .target(bundleIdentifier: "a"), .terminate,
            .idleWaits(enabled: false), .wait(query), .waitGone(query), .exists(query.selector), .tap(query),
            .doubleTap(query), .press(query, seconds: 2), .type(query, text: "hi"),
            .type(nil, text: "focused"), .key(.return),
            .swipe(.left, on: query.selector), .tapAt(Point(x: 0.5, y: 0.5), space: .normalized),
            .elementAt(Point(x: 10, y: 20), space: .pixels),
            .drag(Drag(from: Point(x: 1, y: 1), to: Point(x: 9, y: 9), velocity: .slow, holdSeconds: 0.3)),
            .gesture(
                try Gesture(
                    space: .normalized, touches: [[TouchSample(x: 0, y: 0, t: 0), TouchSample(x: 1, y: 1, t: 1)]])),
            .pause(seconds: 1), .home, .screenshot, .describe, .tree(maxDepth: 4), .audit,
        ]
        for command in commands {
            let step = Step(id: command.action, command)
            XCTAssertEqual(try JSONDecoder().decode(Step.self, from: JSONEncoder().encode(step)), step)
        }
    }

    func testAGestureRejectsWhatXCTestCannotPlay() {
        let press = TouchSample(x: 0, y: 0, t: 1)
        XCTAssertThrowsError(try Gesture(touches: [[press]]))
        XCTAssertThrowsError(try Gesture(touches: [[press, TouchSample(x: 1, y: 1, t: 0.5)]]))
        XCTAssertThrowsError(try Gesture(space: .pixels, touches: [[press, press]]))
        XCTAssertThrowsError(try Gesture(touches: []))
    }

    func testStepsStartTheAppThenTurnIdleWaitsOffAndNameTheRest() throws {
        let plan = Plan(
            bundleIdentifier: "com.example.app", initialState: .launch, launchArguments: ["-x"], waitsForIdle: false,
            commands: [Step(.screenshot), Step(id: "mine", .home)])

        XCTAssertEqual(
            plan.steps,
            [
                Step(id: "launch", .launch(Launch(bundleIdentifier: "com.example.app", arguments: ["-x"]))),
                Step(id: "idle-waits-off", .idleWaits(enabled: false)),
                Step(id: "1-screenshot", .screenshot),
                Step(id: "mine", .home),
            ])
        XCTAssertEqual(
            Plan(bundleIdentifier: "a", initialState: .none, commands: []).steps,
            [Step(id: "target", .target(bundleIdentifier: "a"))])
    }

    func testAnUnknownActionOrVersionFailsToDecode() {
        XCTAssertThrowsError(try JSONDecoder().decode(Step.self, from: Data(#"{"action": "fly"}"#.utf8)))
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                Plan.self, from: Data(#"{"version": 1, "bundleIdentifier": "a", "commands": []}"#.utf8)))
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
    /// The README points at these files. A change to the plan format that
    /// they do not follow fails here.
    func testEveryExamplePlanDecodes() throws {
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Examples").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            XCTAssertNoThrow(try JSONDecoder().decode(Plan.self, from: Data(contentsOf: file)), file.lastPathComponent)
        }
    }
}
