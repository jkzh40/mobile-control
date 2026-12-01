import Foundation
import XCTest

@testable import MobileControlKit

final class AssertionTests: XCTestCase {
    private func node(_ type: String, id: String = "", value: String? = nil, enabled: Bool = true) -> ElementNode {
        ElementNode(
            type: type, identifier: id, label: "", title: "", value: value, placeholder: nil, enabled: enabled,
            selected: false, frame: Frame(x: 0, y: 0, width: 10, height: 10), children: [])
    }

    private var tree: ElementNode {
        var root = node("application")
        root.children = [node("switch", id: "wifi", value: "0", enabled: false), node("cell"), node("cell")]
        return root
    }

    private func command(_ json: String) throws -> Command {
        try JSONDecoder().decode(Command.self, from: Data(json.utf8))
    }

    /// An agent reads why the check failed from the error, without another
    /// call: each unmet expectation with what the screen shows.
    func testAFailedAssertNamesEachUnmetExpectationWithItsActualValue() throws {
        let wifi = ElementSelector(type: .switch, identifier: "wifi")

        let failures = ElementExpectation(value: "1", enabled: false, hittable: true).failures(of: wifi, in: tree) {
            _ in false
        }

        XCTAssertEqual(failures, [#"value is "0", not "1""#, "hittable is false, not true"])
        XCTAssertEqual(
            ElementExpectation(count: 3).failures(of: ElementSelector(type: .cell), in: tree) { _ in nil },
            ["2 elements match, not 3"])
        XCTAssertEqual(
            ElementExpectation(exists: false).failures(of: wifi, in: tree) { _ in nil }, ["the element exists"])
        XCTAssertEqual(
            ElementExpectation(value: "1").failures(of: ElementSelector(identifier: "gone"), in: tree) { _ in nil },
            ["no element matches"])
    }

    func testAnAssertThatCannotHoldFailsToDecode() throws {
        let decoded = try command(
            #"{"action": "assert", "selector": {"type": "cell"}, "count": 2}"#)
        XCTAssertEqual(
            decoded, .assert(ElementQuery(ElementSelector(type: .cell), timeout: 0), ElementExpectation(count: 2)))
        for json in [
            #"{"action": "assert", "selector": {"type": "cell"}, "count": 2, "value": "a"}"#,
            #"{"action": "assert", "selector": {"type": "cell", "index": 1}, "count": 1}"#,
            #"{"action": "assert", "selector": {"identifier": "x"}, "exists": false, "enabled": true}"#,
        ] {
            XCTAssertThrowsError(try command(json), json)
        }
    }
}
