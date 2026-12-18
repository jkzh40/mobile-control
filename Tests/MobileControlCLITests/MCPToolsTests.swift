import Foundation
import MobileControlCore
import MobileControlKit
import XCTest

@testable import MobileControlCLI

final class MCPToolsTests: XCTestCase {
    /// A tool missing here fails the schema test.
    private func decodedKeys(_ tool: String) -> Set<String>? {
        switch tool {
        case "list_devices": QueryArguments.keys
        case "list_apps": AppsArguments.keys
        case "start_session": SessionArguments.keys
        case "stop_session", "stop_recording": DeviceArguments.keys
        case "run_steps": RunStepsArguments.keys
        case "screenshot": ScreenshotArguments.keys
        case "tree": TreeArguments.keys
        case "element_at": CommandArguments.keys("elementAt", app: true)
        case "see", "find", "compare": CommandArguments.keys(tool, app: true)
        case "wait_for_screen": CommandArguments.keys("waitScreen", app: false)
        case "location":
            CommandArguments.keys("location", "locationRoute", "clearLocation", app: false).union(["clear"])
        case "start_recording": RecordingArguments.keys
        case "clip_video": ClipArguments.keys
        case "journal": JournalArguments.keys
        case "report": ReportArguments.keys
        case "watch": WatchArguments.keys
        case "run_plan": RunPlanArguments.keys
        case "diff_runs": DiffRunsArguments.keys
        case "crawl": CrawlArguments.keys
        case "deep_links": DeepLinksArguments.keys
        default: nil
        }
    }

    /// Fails when a field is added to a tool's schema or to the type its call
    /// decodes, but not to both.
    func testEachToolsSchemaListsTheKeysItsCallDecodes() throws {
        for definition in MCPToolCatalog.definitions {
            let name = try XCTUnwrap(definition["name"]?.string)
            guard case .object(let properties)? = definition["inputSchema"]?["properties"] else {
                return XCTFail("\(name) has no properties")
            }
            XCTAssertEqual(Set(properties.keys), decodedKeys(name), name)
        }
    }

    /// Fails when an action is added without telling the model about it.
    func testTheRunStepsDescriptionNamesEveryAction() throws {
        let runSteps = try XCTUnwrap(MCPToolCatalog.definitions.first { $0["name"]?.string == "run_steps" })
        let description = try XCTUnwrap(runSteps["description"]?.string)
        let words = Set(description.split { !$0.isLetter }.map(String.init))
        XCTAssertEqual(Command.actions.subtracting(words), [])
    }

    /// Claude Code cuts server instructions and a tool description it loads up
    /// front after 4,096 characters, and its tool search matches only those.
    func testTheInstructionsAndEachDescriptionFitClaudeCodesCut() throws {
        XCTAssertLessThanOrEqual(MCPToolCatalog.instructions.count, 4096)
        for definition in MCPToolCatalog.definitions {
            let name = try XCTUnwrap(definition["name"]?.string)
            XCTAssertLessThanOrEqual(try XCTUnwrap(definition["description"]?.string).count, 4096, name)
        }
    }

    /// Fails if a tool's arguments go back to being read one by one, which
    /// drops a misspelt key and uses the default.
    func testAToolRejectsAKeyItDoesNotDecode() {
        let tools = MCPTools(projectRoot: nil)
        for (tool, arguments) in [
            ("journal", JSONValue.object(["lastStep": .number(5)])),
            ("wait_for_screen", .object(["bundleIdentifier": .string("com.example.app")])),
        ] {
            let result = tools.call(tool, arguments: arguments)
            XCTAssertTrue(result.isError, tool)
            let text = result.content.first?["text"]?.string ?? ""
            XCTAssertTrue(text.contains("unknown key"), "\(tool): \(text)")
        }
    }

    /// Fails when run_steps drops launchConsole without initialState launch,
    /// which plays the steps with no console.
    func testRunStepsLaunchConsoleRelaunchesOrFails() throws {
        func arguments(_ initialState: String?) throws -> RunStepsArguments {
            var object: [String: JSONValue] = [
                "bundleIdentifier": .string("a"), "launchConsole": .bool(true), "steps": .array([]),
            ]
            if let initialState { object["initialState"] = .string(initialState) }
            return try JSONValue.object(object).arguments(RunStepsArguments.self)
        }
        let implied = try arguments(nil).plan()
        XCTAssertEqual(implied.initialState, .launch)
        XCTAssertTrue(implied.launchConsole)
        XCTAssertThrowsError(try arguments("activate").plan())
    }

    /// Fails when a screenshot without bundleIdentifier starts an app, or reads
    /// a ref with no app whose tree it belongs to.
    func testAScreenshotWithoutAnAppStartsNoneAndTakesNoRef() throws {
        let crop = try ScreenshotCrop(ref: nil, region: nil, longEdge: 0, type: .jpeg)
        let front = try JSONValue.object([:]).arguments(ScreenshotArguments.self)
        XCTAssertEqual(try front.steps(crop).map(\.command.action), ["screenshot"])
        let ref = try JSONValue.object(["ref": .string("e1")]).arguments(ScreenshotArguments.self)
        XCTAssertThrowsError(try ref.steps(crop))
    }

    /// Fails when watch decodes a reading field but drops it.
    func testWatchReadsTheScreenAsItsReadingFieldsSay() throws {
        let arguments = try JSONValue.object([
            "seconds": .number(5), "scenes": .number(3), "fast": .bool(true), "controls": .bool(false),
            "languages": .array([.string("de-DE")]),
        ]).arguments(WatchArguments.self)
        var expected = ScreenReading()
        expected.fast = true
        expected.controls = false
        expected.languages = ["de-DE"]
        XCTAssertEqual(arguments.reading, expected)
    }
}
