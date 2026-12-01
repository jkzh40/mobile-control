import Foundation
import MobileControlKit
import XCTest

final class SelectorTests: XCTestCase {
    private func node(
        _ type: String, id: String = "", label: String = "", value: String? = nil, _ children: [ElementNode] = []
    ) -> ElementNode {
        ElementNode(
            type: type, identifier: id, label: label, title: "", value: value, placeholder: nil, enabled: true,
            selected: false, frame: Frame(x: 0, y: 0, width: 10, height: 10), children: children)
    }

    private func selector(_ json: String) throws -> ElementSelector {
        try JSONDecoder().decode(ElementSelector.self, from: Data(json.utf8))
    }

    /// Fails if within is left out of the snapshot's matching, which then
    /// acts on the first row's Delete.
    func testWithinScopesADuplicateLabelToItsAncestor() throws {
        let tree = node(
            "application",
            [
                node("cell", label: "Draft", [node("button", label: "Delete")]),
                node("cell", label: "Sent", [node("button", id: "sent.delete", label: "Delete")]),
            ])

        let delete = try selector(
            #"{"type": "button", "label": "Delete", "within": {"type": "cell", "label": "Sent"}}"#)

        XCTAssertEqual(delete.match(in: tree)?.identifier, "sent.delete")
        XCTAssertEqual(delete.matches(in: tree).count, 1)
        XCTAssertEqual(
            try selector(#"{"label": "Delete", "within": {"label": "Archived"}}"#).matches(in: tree), [],
            "an ancestor that is not there scopes to nothing, not to the app")
    }

    /// Fails if the loose fields match exactly or with case, or if a
    /// regular expression matches part of the text instead of all of it.
    func testLooseFieldsMatchPartOfTheTextIgnoringCaseAndRegularExpressionsTheWhole() throws {
        let tree = node(
            "application",
            [
                node("staticText", id: "cart.count", label: "3 Items", value: "updated 12:04"),
                node("staticText", id: "cart.total", label: "Total 3 items"),
            ])

        for (json, ids) in [
            (#"{"labelContains": "items"}"#, ["cart.count", "cart.total"]),
            (#"{"labelMatches": "[0-9]+ Items"}"#, ["cart.count"]),
            (#"{"labelMatches": "Items"}"#, []),
            (#"{"identifierPrefix": "cart.t"}"#, ["cart.total"]),
            (#"{"valueContains": "UPDATED"}"#, ["cart.count"]),
            (#"{"valueMatches": "updated [0-9]{2}:[0-9]{2}"}"#, ["cart.count"]),
        ] {
            XCTAssertEqual(try selector(json).matches(in: tree).map(\.identifier), ids, json)
        }
    }

    /// Fails if a rule that keeps the runner from a query it cannot make,
    /// or from a regular expression NSPredicate would raise on, is dropped.
    func testASelectorThatTheRunnerCannotQueryFailsToDecode() {
        for json in [
            #"{"labelMatches": "(unclosed"}"#, #"{"ref": "e1", "labelContains": "a"}"#,
            #"{"label": "a", "within": {"ref": "e1"}}"#, #"{"text": "Go", "within": {"type": "cell"}}"#,
            #"{"within": {"type": "cell"}}"#,
        ] {
            XCTAssertThrowsError(try selector(json), json)
        }
    }
}
