import MobileControlKit
import XCTest

final class TreeTemplateTests: XCTestCase {
    private func node(
        _ type: String, id: String = "", label: String = "", value: String? = nil, enabled: Bool = true,
        selected: Bool = false, _ children: [ElementNode] = []
    ) -> ElementNode {
        ElementNode(
            type: type, identifier: id, label: label, title: "", value: value, placeholder: nil, enabled: enabled,
            selected: selected, frame: Frame(x: 0, y: 0, width: 10, height: 10), children: children)
    }

    private lazy var settings = node(
        "application", label: "Settings",
        [
            node(
                "table", id: "list",
                [
                    node("cell", label: "Wi-Fi", value: "Jepp-5G", [node("switch", label: "Wi-Fi", value: "1")]),
                    node("cell", label: "Bluetooth", value: "On", selected: true),
                    node("cell", label: "General", enabled: false),
                ]),
            node("button", id: "done", label: "Done", value: #"{"b":"2","a":"1"}"#),
        ])

    private func unmatched(_ template: String) throws -> Int? {
        try TreeTemplate(template).firstUnmatchedLine(in: settings)?.number
    }

    /// Lines leave fields out, and the elements between matched ones
    /// are allowed: a template constrains the tree, it does not copy it.
    func testALineMatchesOnTheFieldsItGives() throws {
        XCTAssertNil(try unmatched("cell"))
        XCTAssertNil(try unmatched(#""Bluetooth""#))
        XCTAssertNil(try unmatched("#done"))
        XCTAssertNil(try unmatched(#"cell "Bluetooth" ="On" selected"#))
        XCTAssertNil(try unmatched("cell disabled"))
        XCTAssertNil(try unmatched(#"button ={"a":"1", "b":"2"}"#))
        XCTAssertEqual(try unmatched(#"cell "General" selected"#), 1)
        XCTAssertEqual(try unmatched(#"cell "Bluetooth" ="Off""#), 1)
        XCTAssertEqual(try unmatched("button disabled"), 1)
    }

    func testALabelOrValueBetweenSlashesIsARegularExpressionTheTextHolds() throws {
        XCTAssertNil(try unmatched(#"cell /^Wi-?Fi$/ =/5G/"#))
        XCTAssertNil(try unmatched("cell /tooth/"))
        XCTAssertEqual(try unmatched("cell /^tooth/"), 1)
        XCTAssertEqual(try unmatched(#"cell "Wi-Fi" =/6G/"#), 1)
    }

    /// Indentation is ancestry: an indented line matches among the
    /// descendants of its parent's element, at any depth.
    func testAnIndentedLineMatchesADescendantOfItsParentsElement() throws {
        XCTAssertNil(try unmatched("application\n   switch \"Wi-Fi\""))
        XCTAssertNil(try unmatched("table #list\n cell \"Wi-Fi\"\n  switch"))
        XCTAssertEqual(try unmatched("table #list\n cell \"Bluetooth\"\n  switch"), 3)
        XCTAssertEqual(try unmatched("button #done\n cell"), 2)
    }

    /// Swift reads "\r\n" as one character, so a file written on Windows
    /// must split on it too.
    func testCRLFLineEndingsSplitLines() throws {
        XCTAssertNil(try unmatched("table #list\r\n cell \"Wi-Fi\"\r\n  switch\r\n"))
        XCTAssertEqual(try unmatched("table #list\r\n cell \"Bluetooth\"\r\n  switch"), 3)
    }

    /// Siblings match in tree order, and a later sibling lies outside the
    /// earlier one's element.
    func testSiblingsMatchInTreeOrder() throws {
        XCTAssertNil(try unmatched("cell \"Wi-Fi\"\ncell \"General\"\nbutton"))
        XCTAssertEqual(try unmatched("cell \"General\"\ncell \"Wi-Fi\""), 2)
        XCTAssertEqual(try unmatched("cell \"Wi-Fi\"\nswitch"), 2)
    }

    /// /e/ first matches the application, whose subtree leaves no room
    /// for a later sibling: the matcher tries Bluetooth next.
    func testALineTriesEachCandidateBeforeItFails() throws {
        XCTAssertNil(try unmatched("/e/\ncell \"General\""))
    }

    /// The error names the line a person fixes: the first that does not
    /// match once those before it do.
    func testTheFirstLineWithoutAMatchIsReported() throws {
        let template = try TreeTemplate(
            """
            application "Settings"
             cell "Wi-Fi"
             cell "Bluetooth"
             cell "Genral"
             button "Done"
            """)
        let line = template.firstUnmatchedLine(in: settings)
        XCTAssertEqual(line?.number, 4)
        XCTAssertEqual(line?.text, #"cell "Genral""#)
        XCTAssertEqual(line?.nearbySelector, ElementSelector(label: "Genral"))
    }

    /// tree --template gives a starting template, which must match the
    /// screen it came from, quotes and backslashes in labels included.
    func testATreesTemplateMatchesTheTree() throws {
        settings.children?.append(node("staticText", id: "a b", label: #"say "hi" \ bye"#))
        let text = TreeTemplate.text(settings)
        XCTAssertTrue(text.contains(#"cell "Bluetooth" ="On" selected"#), text)
        XCTAssertTrue(text.contains(##"staticText "say \"hi\" \\ bye" #"a b""##), text)
        XCTAssertNil(try TreeTemplate(text).firstUnmatchedLine(in: settings))

        settings.children?[1].label = "Close"
        XCTAssertEqual(
            try TreeTemplate(text).firstUnmatchedLine(in: settings)?.text, ##"button "Done" #done ={"a":"1","b":"2"}"##)
    }

    /// A pasted tree line carries a ref and a frame, which differ between
    /// runs and devices.
    func testATemplateRejectsRefsFramesAndUnknownFields() {
        for text in [
            #"e12 button "Done""#, #"button "Done" @1,2,3x4"#, "button button", "button placeholder=x", "",
            "button /[/",
        ] {
            XCTAssertThrowsError(try TreeTemplate(text), text)
        }
    }
}
