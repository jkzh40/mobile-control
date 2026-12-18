import MobileControlKit
import XCTest

@testable import MobileControlCore

/// Over trees recorded in Settings on an iPhone 17 Pro simulator, iOS 27.0.
final class CrawlTests: XCTestCase {
    private func recorded(_ name: String) throws -> ElementNode {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/settings-\(name).json")
        return try JSONDecoder().decode(ElementNode.self, from: Data(contentsOf: file))
    }

    private func look(_ value: UInt8, orientation: ScreenOrientation = .portrait) -> FrameSignature {
        FrameSignature(
            pixels: [UInt8](repeating: value, count: FrameSignature.side * FrameSignature.side),
            orientation: orientation)
    }

    private func fingerprint(_ tree: ElementNode, look value: UInt8 = 200) -> ScreenFingerprint {
        ScreenFingerprint(tree: tree, signature: look(value))
    }

    /// Each node of tree, changed by change.
    private func changing(_ tree: ElementNode, _ change: (inout ElementNode) -> Void) -> ElementNode {
        var node = tree
        change(&node)
        node.children = node.children?.map { changing($0, change) }
        return node
    }

    /// tree without the elements that hold an element identified so.
    private func removing(_ identifier: String, from tree: ElementNode) -> ElementNode {
        var node = tree
        node.children = node.children?.filter { !holds(identifier, $0) }.map { removing(identifier, from: $0) }
        return node
    }

    private func holds(_ identifier: String, _ node: ElementNode) -> Bool {
        node.identifier == identifier
            || (node.type == "cell" && (node.children ?? []).contains { $0.identifier == identifier })
    }

    private func find(_ identifier: String, in node: ElementNode) -> ElementNode? {
        if node.identifier == identifier { return node }
        return node.children?.lazy.compactMap { self.find(identifier, in: $0) }.first
    }

    func testAScreenKeepsItsFingerprintWhenItsTextsAndARowChange() throws {
        let root = try recorded("root")
        var changed = changing(root) { node in
            node.label = node.label.isEmpty ? "" : node.label + " (changed)"
            node.value = node.value.map { $0 + "1" }
        }
        changed = removing("com.apple.settings.spotlightIndexingProgress", from: changed)

        XCTAssertTrue(fingerprint(root).matches(fingerprint(changed, look: 210)))
    }

    /// A pushed screen's tree held the screen it covered, slid to x -121,
    /// for a moment after the tree settled.
    func testAScreenThatSlidAwayLeavesTheFingerprintAlone() throws {
        let accessibility = try recorded("accessibility")
        let sidebar = try XCTUnwrap(find("com.apple.settings.sidebar.collectionView", in: try recorded("root")))
        var lingering = accessibility
        lingering.children?.insert(changing(sidebar) { $0.frame.x -= 121 }, at: 1)

        XCTAssertTrue(fingerprint(accessibility).matches(fingerprint(lingering)))
        XCTAssertFalse(fingerprint(accessibility).matches(fingerprint(try recorded("general"))))
    }

    func testScreensWithOtherTitlesDiffer() throws {
        let about = try recorded("about")
        let renamed = changing(about) { node in
            if node.type == "navigationBar" { node.identifier = "Legal" }
        }

        XCTAssertEqual(fingerprint(about).titles, ["About"])
        XCTAssertFalse(fingerprint(about).matches(fingerprint(renamed)))
    }

    func testAnotherLookOrOrientationIsAnotherScreen() throws {
        let general = try recorded("general")
        let light = ScreenFingerprint(tree: general, signature: look(240))

        XCTAssertTrue(light.matches(ScreenFingerprint(tree: general, signature: look(220))))
        XCTAssertFalse(light.matches(ScreenFingerprint(tree: general, signature: look(30))), "dark appearance")
        XCTAssertFalse(
            light.matches(ScreenFingerprint(tree: general, signature: look(240, orientation: .landscapeLeft))))
    }

    func testTheGraphAddsEachScreenOnceAndKnowsThePathToIt() throws {
        let root = try recorded("root")
        let general = try recorded("general")
        let about = try recorded("about")
        let tap = { (identifier: String) in
            CrawlTarget(selector: ElementSelector(type: .button, identifier: identifier))
        }
        var graph = CrawlGraph()
        let first = graph.start(fingerprint(root))
        let toGeneral = graph.record(
            .init(from: "s1", target: tap("com.apple.settings.general"), outcome: .screen),
            reaching: fingerprint(general))
        let toAbout = graph.record(
            .init(from: "s2", target: tap("com.apple.settings.general.about"), outcome: .screen),
            reaching: fingerprint(about))
        let back = graph.record(
            .init(from: "s3", target: tap("BackButton"), outcome: .screen),
            reaching: fingerprint(changing(general) { $0.value = $0.value.map { $0 + "1" } }))
        let rowGone = graph.record(
            .init(from: "s2", target: tap("BackButton"), outcome: .screen),
            reaching: fingerprint(removing("com.apple.settings.spotlightIndexingProgress", from: root)))
        let crash = graph.record(
            .init(from: "s1", target: tap("com.apple.settings.camera"), outcome: .crashed), reaching: nil)

        XCTAssertEqual(graph.screens.map(\.id), ["s1", "s2", "s3"])
        XCTAssertEqual(graph.screens.map(\.depth), [0, 1, 2])
        XCTAssertEqual([toGeneral.added, toAbout.added, back.added, rowGone.added], [true, true, false, false])
        XCTAssertEqual(back.screen, toGeneral.screen)
        XCTAssertEqual(rowGone.screen, first)
        XCTAssertEqual(graph.edges.map(\.to), ["s2", "s3", "s2", "s1", nil])
        XCTAssertNil(crash.screen)
        XCTAssertEqual(graph.path(to: try XCTUnwrap(toAbout.screen)), [toGeneral.edge, toAbout.edge])
        XCTAssertEqual(graph.path(to: first), [])
    }

    func testTheCrawlTapsWhatAPlanCanFindAgainAndLeavesTheRestAlone() throws {
        let general = try recorded("general")
        let names = try CrawlRules(deny: "Fonts").targets(in: general).targets.map(\.name)

        XCTAssertTrue(names.contains("tap type=button, identifier=com.apple.settings.general.about"))
        XCTAssertFalse(names.contains { $0.contains("fonts") }, "--deny")
        XCTAssertFalse(names.contains { $0.contains("BackButton") }, "the way back")

        let root = try recorded("root")
        let tapping = try CrawlRules().targets(in: root).targets.map(\.name)
        XCTAssertFalse(tapping.contains { $0.contains("Dictate") }, "two buttons share the identifier")
        XCTAssertFalse(tapping.contains { $0.contains("searchField") }, "no variable names the field")
        let typing = try CrawlRules(variables: ["Search": "Wi-Fi"]).targets(in: root).targets
        XCTAssertEqual(typing.first { $0.text != nil }?.name, "type type=searchField, label=Search")

        let about = try CrawlRules().targets(in: try recorded("about"))
        XCTAssertTrue(about.targets.map(\.name).contains("tap type=cell, identifier=NAME_CELL_ID"))
        XCTAssertFalse(
            about.targets.map(\.name).contains("tap type=button, identifier=NAME_CELL_ID"), "the cell's button")
    }

    /// An iPad sidebar's cell has no identifier or label and holds the button the crawl taps.
    func testABareCellAroundAnElementIsNotListedAsSkipped() throws {
        let sidebarLike = changing(try recorded("about")) { node in
            if node.type == "cell", node.identifier == "NAME_CELL_ID" {
                node.identifier = ""
                node.label = ""
            }
        }
        let about = try CrawlRules().targets(in: sidebarLike)

        XCTAssertTrue(about.targets.map(\.name).contains("tap type=button, identifier=NAME_CELL_ID"))
        XCTAssertFalse(about.skipped.contains { $0.hasPrefix("cell") && $0.hasSuffix(": no identifier or label") })
    }
}
