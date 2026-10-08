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

    func testAPointOutsideFindsNothingAndTheResultHasNoChildren() {
        XCTAssertEqual(window.path(to: Point(x: 150, y: 15)), [])
        XCTAssertTrue(window.path(to: Point(x: 5, y: 15)).allSatisfy { $0.children == nil })
    }
}
