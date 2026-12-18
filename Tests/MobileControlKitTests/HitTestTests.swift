import MobileControlKit
import XCTest

final class HitTestTests: XCTestCase {
    private func node(_ label: String, _ frame: Frame, _ children: [ElementNode]? = []) -> ElementNode {
        ElementNode(
            type: "other", identifier: "", label: label, title: "", value: nil, placeholder: nil, enabled: true,
            selected: false, frame: frame, children: children)
    }

    private lazy var window = node(
        "window", Frame(x: 0, y: 0, width: 100, height: 100),
        [
            node(
                "list", Frame(x: 0, y: 0, width: 100, height: 80),
                [
                    node(
                        "row", Frame(x: 0, y: 10, width: 100, height: 20),
                        [node("button", Frame(x: 0, y: 10, width: 20, height: 20))])
                ]),
            // Listed later and as large as the window, as SwiftUI lists a toolbar's container.
            node(
                "toolbar", Frame(x: 0, y: 0, width: 100, height: 100),
                [node("empty", Frame(x: 0, y: 60, width: 0, height: 0))]),
            node("badge", Frame(x: 50, y: 50, width: 10, height: 10)),
            node("badge above", Frame(x: 50, y: 50, width: 10, height: 10)),
        ])

    func testTheSmallestElementUnderThePointWinsOverALaterWindowSizedContainer() {
        XCTAssertEqual(window.path(to: Point(x: 5, y: 15)).map(\.label), ["window", "list", "row", "button"])
        XCTAssertEqual(window.path(to: Point(x: 50, y: 15)).map(\.label), ["window", "list", "row"])
    }

    func testOfEqualSizesTheLaterElementWins() {
        XCTAssertEqual(window.path(to: Point(x: 55, y: 55)).map(\.label), ["window", "badge above"])
    }

    /// A tap at the centre of a field under the keyboard would press a key,
    /// and a tap on a key is meant for the keyboard.
    func testTheKeyboardCoversWhatLiesUnderItButNotItsOwnKeys() {
        let key = ElementNode(
            type: "key", identifier: "", label: "q", title: "", value: nil, placeholder: nil, enabled: true,
            selected: false, frame: Frame(x: 0, y: 70, width: 10, height: 10), children: [])
        var keyboard = node("keyboard", Frame(x: 0, y: 60, width: 100, height: 40), [key])
        keyboard.type = "keyboard"
        let field = node("field", Frame(x: 0, y: 65, width: 100, height: 20))
        let app = node("app", Frame(x: 0, y: 0, width: 100, height: 100), [field, keyboard])

        XCTAssertEqual(app.keyboard(covering: field.frame.center, apartFrom: field), keyboard)
        XCTAssertNil(app.keyboard(covering: key.frame.center, apartFrom: key))
        XCTAssertNil(app.keyboard(covering: Point(x: 50, y: 30), apartFrom: field))
    }

    /// hideKeyboard taps the hide key, and without one names the keys that
    /// are words, which a step could press instead.
    func testTheKeyboardsHideKeyAndItsNamedKeys() {
        func key(_ type: String, _ label: String) -> ElementNode {
            var key = node(label, Frame(x: 0, y: 70, width: 10, height: 10))
            key.type = type
            return key
        }
        let hide = key("button", "Hide keyboard")
        var padding = key("key", "Padding-Left")
        padding.frame = Frame(x: 0, y: 60, width: 0, height: 0)
        var keyboard = node(
            "", Frame(x: 0, y: 60, width: 100, height: 40),
            [
                node(
                    "layout", Frame(x: 0, y: 60, width: 100, height: 40),
                    [key("key", "q"), key("key", "return"), padding, hide])
            ])
        keyboard.type = "keyboard"
        let app = node(
            "app", Frame(x: 0, y: 0, width: 100, height: 100),
            [node("field", Frame(x: 0, y: 10, width: 100, height: 20)), keyboard])

        XCTAssertEqual(app.keyboard, keyboard)
        XCTAssertEqual(app.keyboard?.hideKey, hide)
        XCTAssertEqual(app.keyboard?.namedKeys.map(\.label), ["return", "Hide keyboard"])
        XCTAssertNil(
            node(
                "app", Frame(x: 0, y: 0, width: 100, height: 100),
                [node("field", Frame(x: 0, y: 10, width: 100, height: 20))]
            ).keyboard)
    }

    func testATapReachesTheElementThroughItselfADescendantOrAContainerBelowTheWindow() {
        let magnifier = node("magnifier", Frame(x: 0, y: 0, width: 10, height: 10))
        let field = node("field", Frame(x: 0, y: 0, width: 50, height: 10), [magnifier])
        let row = node("row", Frame(x: 0, y: 5, width: 50, height: 20))
        var window = node("window", Frame(x: 0, y: 0, width: 100, height: 100), [field, row])
        window.type = "window"
        let app = node("app", Frame(x: 0, y: 0, width: 100, height: 100), [window])

        XCTAssertNil(magnifier.tapObstacle(hit: [app, window, field, magnifier]))
        XCTAssertNil(field.tapObstacle(hit: [app, window, field, magnifier]))
        XCTAssertNil(magnifier.tapObstacle(hit: [app, window, field]))
        XCTAssertEqual(row.tapObstacle(hit: [app, window, field]), .covered(field))
        XCTAssertEqual(row.tapObstacle(hit: [app, window]), .covered(window))
        XCTAssertEqual(window.tapObstacle(hit: [app]), .covered(app))

        var disabled = row
        disabled.enabled = false
        XCTAssertEqual(disabled.tapObstacle(hit: [app, window, disabled]), .disabled)
    }

    /// An action checks its target alone against the last tree: a row that
    /// scrolled keeps its ref and takes the tap at its new frame, and a
    /// reused cell that now shows another label does not.
    func testAReadTargetMovesInTheLastTreeUnlessItNowStandsForAnotherElement() {
        var row = window.children![0].children![0]
        row.ref = "e3"
        let last = window.replacing(at: [0, 0], with: row)
        let path = last.indexPath(to: row)
        XCTAssertEqual(path, [0, 0])

        var scrolled = node("row", Frame(x: 0, y: 40, width: 100, height: 20), nil)
        scrolled.enabled = false
        let moved = row.reread(as: scrolled)
        XCTAssertEqual(moved?.frame, scrolled.frame)
        XCTAssertEqual(moved?.enabled, false)
        XCTAssertEqual(moved?.ref, "e3")
        XCTAssertEqual(moved?.children, row.children)
        let checked = last.replacing(at: [0, 0], with: moved!)
        XCTAssertEqual(checked.nodes(along: [0, 0])?.last, moved)
        XCTAssertEqual(checked.children?[1], window.children?[1])

        XCTAssertNil(row.reread(as: node("another row", scrolled.frame, nil)))
    }

    private func typed(_ type: String, _ label: String, _ x: Double, _ children: [ElementNode]? = []) -> ElementNode {
        var element = node(label, Frame(x: x, y: 0, width: 40, height: 20), children)
        element.type = type
        return element
    }

    /// Fails if a tap on a Settings switch row lands at the row's centre,
    /// which leaves its toggle as it was, or if a switch with no single
    /// toggle inside, or a cell, gives the tap away.
    func testATapOnASwitchActsOnTheOneSwitchInsideIt() {
        let toggle = typed("switch", "", 700)
        let row = typed("switch", "Moving Map", 0, [toggle])
        XCTAssertEqual(row.tapTarget, toggle)
        XCTAssertEqual(toggle.tapTarget, toggle)
        let pair = typed("switch", "Pair", 0, [toggle, typed("switch", "", 750)])
        XCTAssertEqual(pair.tapTarget, pair)
        let cell = typed("cell", "", 0, [toggle])
        XCTAssertEqual(cell.tapTarget, cell)
    }

    /// Fails if the hint lists a disabled control, text, a row's toggle
    /// beside the row, or more than hintControls lines, or appears for an
    /// element without controls.
    func testAnUnchangedTapHintListsTheEnabledControlsInside() {
        var disabled = typed("button", "Off", 10)
        disabled.enabled = false
        let buttons = (1...6).map { typed("button", "B\($0)", Double($0) * 50) }
        var cell = typed("cell", "", 0, [typed("staticText", "Title", 0), disabled] + buttons)
        cell.ref = "e1"
        XCTAssertEqual(
            cell.unchangedTapHint,
            "nothing changed. e1 cell holds enabled controls that may take the tap: "
                + buttons.prefix(5).map(CompactTree.line).joined(separator: "; ") + "; and 1 more")
        XCTAssertNil(typed("cell", "", 0, [typed("staticText", "Title", 0)]).unchangedTapHint)
        let row = typed("switch", "Moving Map", 0, [typed("switch", "", 700)])
        XCTAssertEqual(
            typed("cell", "", 0, [row]).unchangedTapHint,
            "nothing changed. cell holds enabled controls that may take the tap: " + CompactTree.line(row))
    }

    /// Fails if a cover's error lists an image, an empty text, a button
    /// without a label or identifier, a button's own text, or more than
    /// coverContents lines.
    func testACoversHintListsTheTextsAndButtonsItHolds() {
        let texts = (1...8).map { typed("staticText", "Line \($0)", Double($0)) }
        let ok = typed("button", "OK", 10, [typed("staticText", "OK", 10)])
        let dialog = typed(
            "other", "", 0,
            [typed("image", "Logo", 0), typed("staticText", "", 0), typed("button", "", 0)] + texts + [ok])
        let cover = typed("other", "", 0, [dialog])
        XCTAssertEqual(cover.heldTextsAndButtons, texts + [ok])
        XCTAssertEqual(
            ElementNode.coverHint(cover.heldTextsAndButtons, held: true),
            "It holds: " + texts.map(CompactTree.line).joined(separator: "; ") + "; and 1 more")
        XCTAssertNil(ElementNode.coverHint([], held: false))
    }

    /// Fails if the elements that may show in front of a backdrop include
    /// one whose centre lies outside it.
    func testTheCandidatesInFrontOfABackdropLieInsideIt() {
        let inside = typed("button", "Unlock", 10)
        let outside = typed("staticText", "Clock", 300)
        let backdrop = typed("button", "", 0)
        let app = node("app", Frame(x: 0, y: 0, width: 400, height: 20), [outside, backdrop, inside])
        XCTAssertEqual(app.textsAndButtons(inside: Frame(x: 0, y: 0, width: 100, height: 20)), [inside])
    }

    func testAPointOutsideFindsNothingAndTheResultHasNoChildren() {
        XCTAssertEqual(window.path(to: Point(x: 150, y: 15)), [])
        XCTAssertTrue(window.path(to: Point(x: 5, y: 15)).allSatisfy { $0.children == nil })
    }
}
