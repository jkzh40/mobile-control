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

    /// An agent reads why the check failed from the error, without another
    /// call: each unmet expectation with what the screen shows.
    func testAFailedAssertNamesEachUnmetExpectationWithItsActualValue() throws {
        let wifi = ElementSelector(type: .switch, identifier: "wifi")

        let failures = ElementExpectation(value: "1", enabled: false, hittable: true).failures(of: wifi, in: tree) {
            _ in false
        }

        XCTAssertEqual(failures, [#"value is "0", not "1""#, "hittable is false, not true"])
        XCTAssertEqual(
            ElementExpectation(valueContains: "1").failures(of: wifi, in: tree) { _ in nil },
            [#"value is "0", which does not contain "1""#])
        XCTAssertEqual(
            ElementExpectation(count: 3).failures(of: ElementSelector(type: .cell), in: tree) { _ in nil },
            ["2 elements match, not 3"])
        XCTAssertEqual(
            ElementExpectation(exists: false).failures(of: wifi, in: tree) { _ in nil }, ["the element exists"])
        XCTAssertEqual(
            ElementExpectation(value: "1").failures(of: ElementSelector(identifier: "gone"), in: tree) { _ in nil },
            ["no element matches"])
    }
}
