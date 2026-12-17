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

    func testAPointOutsideFindsNothingAndTheResultHasNoChildren() {
        XCTAssertEqual(window.path(to: Point(x: 150, y: 15)), [])
        XCTAssertTrue(window.path(to: Point(x: 5, y: 15)).allSatisfy { $0.children == nil })
    }
}
