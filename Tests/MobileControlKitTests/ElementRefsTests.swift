import MobileControlKit
import XCTest

final class ElementRefsTests: XCTestCase {
    private func node(
        _ type: String, id: String = "", label: String = "", _ children: [ElementNode]? = []
    ) -> ElementNode {
        ElementNode(
            type: type, identifier: id, label: label, title: "", value: nil, placeholder: nil, enabled: true,
            selected: false, frame: Frame(x: 0, y: 0, width: 10, height: 10), children: children)
    }

    private func refs(_ tree: ElementNode) -> [String: String] {
        var found: [String: String] = [:]
        func visit(_ node: ElementNode) {
            found["\(node.type)#\(node.identifier)'\(node.label)"] = node.ref
            node.children?.forEach(visit)
        }
        visit(tree)
        return found
    }

    /// An app that moves its content into a panel container, as FliteDeck
    /// does, keeps the refs of identified elements and of the elements under them.
    func testAnElementKeepsItsRefWhenItsContainersChange() {
        var registry = ElementRefs()
        let toolbar = node(
            "other", id: "toolbar", [node("button", label: "Back"), node("button", id: "save", label: "Save")])
        let before = registry.assign(node("application", label: "App", [node("other", [toolbar])]))
        let moved = node(
            "other", id: "toolbar", [node("button", label: "Back"), node("button", id: "save", label: "Saving…")])
        let after = registry.assign(
            node("application", label: "App", [node("other", [node("other", id: "panel", [node("other", [moved])])])]))

        let old = refs(before)
        let new = refs(after)
        XCTAssertEqual(new["other#toolbar'"], old["other#toolbar'"])
        XCTAssertEqual(new["button#'Back"], old["button#'Back"])
        XCTAssertEqual(new["button#save'Saving…"], old["button#save'Save"])
    }

    /// Settings gives every row's chevron the same identifier. A row's
    /// chevron keeps its ref when the rows above it scroll away.
    func testARowsElementsKeepTheirRefsWhenRowsAboveScrollAway() {
        func row(_ id: String) -> ElementNode {
            node("cell", [node("button", id: id, [node("staticText", label: "0"), node("image", id: "chevron")])])
        }
        var registry = ElementRefs()
        let before = registry.assign(node("application", [node("collectionView", [row("camera"), row("bluetooth")])]))
        let after = registry.assign(node("application", [node("collectionView", [row("bluetooth")])]))

        let bluetooth = { (tree: ElementNode) in tree.children?[0].children?.last?.children?[0] }
        XCTAssertEqual(bluetooth(after)?.ref, bluetooth(before)?.ref)
        XCTAssertEqual(bluetooth(after)?.children?[0].ref, bluetooth(before)?.children?[0].ref)
        XCTAssertEqual(bluetooth(after)?.children?[1].ref, bluetooth(before)?.children?[1].ref)
        XCTAssertNotEqual(
            before.children?[0].children?[0].children?[0].children?[1].ref, bluetooth(before)?.children?[1].ref)
    }

    func testEqualElementsGetTheirOwnRefsAndANewElementNeverTakesAnOldRef() {
        var registry = ElementRefs()
        let first = registry.assign(node("application", [node("cell", label: "Row"), node("cell", label: "Row")]))
        XCTAssertNotEqual(first.children?[0].ref, first.children?[1].ref)

        let second = registry.assign(node("application", [node("cell", label: "Other")]))
        let used = Set([first.ref, first.children?[0].ref, first.children?[1].ref].compactMap { $0 })
        XCTAssertFalse(used.contains(second.children?[0].ref ?? ""))
        XCTAssertEqual(registry.lastSeen(first.children?[1].ref ?? "")?.label, "Row")
    }

    func testAnElementIsFoundAgainByItsIdentifierElseItsLabel() {
        XCTAssertEqual(
            ElementSelector(findingAgain: "static_text", identifier: "title", label: "Hello"),
            ElementSelector(type: .staticText, identifier: "title"))
        XCTAssertEqual(
            ElementSelector(findingAgain: "Button", identifier: "", label: "Done"),
            ElementSelector(type: .button, label: "Done"))
        XCTAssertNil(ElementSelector(findingAgain: "button", identifier: "", label: nil))
    }

    /// A replay finds the element with firstMatch unless the selector gives
    /// its index, so a third row labelled Edit needs index 2.
    func testAnElementThatSharesItsLabelIsFoundAgainByItsIndexInTreeOrder() {
        var registry = ElementRefs()
        let tree = registry.assign(
            node(
                "application", label: "Edit",
                [
                    node("cell", [node("button", label: "Edit")]),
                    node("cell", [node("button", label: "Edit"), node("button", label: "Delete")]),
                    node("button", label: "Edit"),
                    node("button", label: "more"),
                    node("button", id: "more"),
                ]))
        let third = tree.children![2]
        let delete = tree.children![1].children![1]
        let more = tree.children![4]

        XCTAssertEqual(
            ElementSelector(findingAgain: third, in: tree), ElementSelector(type: .button, label: "Edit", index: 2))
        XCTAssertEqual(ElementSelector(findingAgain: delete, in: tree), ElementSelector(type: .button, label: "Delete"))
        XCTAssertEqual(
            ElementSelector(findingAgain: more, in: tree), ElementSelector(type: .button, identifier: "more"),
            "an identifier matches identifiers only, not the label more")
        for element in [third, delete, more] {
            XCTAssertEqual(ElementSelector(findingAgain: element, in: tree)?.match(in: tree), element)
        }
        XCTAssertNil(ElementSelector(type: .button, label: "Edit", index: 3).match(in: tree))
        XCTAssertEqual(
            ElementSelector(label: "Edit").match(in: tree), tree.children![0].children![0],
            "the root does not count, as XCUITest's descendants")
    }

    /// A picker wheel has neither an identifier nor a label, so adjust finds
    /// it again by its index among the wheels.
    func testAnElementWithoutIdentifierOrLabelIsFoundAgainByItsTypeAndIndex() {
        var registry = ElementRefs()
        let tree = registry.assign(
            node("application", label: "Clock", [node("picker", [node("pickerWheel"), node("pickerWheel")])]))
        let minutes = tree.children![0].children![1]
        XCTAssertNil(ElementSelector(findingAgain: minutes, in: tree))
        XCTAssertEqual(
            ElementSelector(findingAgainByType: minutes, in: tree), ElementSelector(type: .pickerWheel, index: 1))
        XCTAssertEqual(ElementSelector(findingAgainByType: minutes, in: tree)?.match(in: tree), minutes)
    }

    /// A misspelt identifier points at the element it meant, not at every
    /// element that shares a word with it.
    func testASelectorThatFindsNothingNamesTheElementsItMayHaveMeant() {
        var registry = ElementRefs()
        let tree = registry.assign(
            node(
                "application",
                [
                    node("navigationBar", id: "Settings"), node("button", id: "com.apple.settings.general"),
                    node("other", id: "com.apple.settings.generl.title"), node("staticText", label: "General"),
                ]))

        XCTAssertEqual(
            ElementSelector(type: .button, identifier: "com.apple.settings.generl").nearby(in: tree).map(\.identifier),
            ["com.apple.settings.general", "com.apple.settings.generl.title"], "the closest first")
        XCTAssertEqual(
            ElementSelector(type: .button, label: "general").nearby(in: tree).map(\.label), ["General"],
            "the same label, whatever its type and case")
    }
}
