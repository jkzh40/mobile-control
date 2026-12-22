import MobileControlKit
import XCTest

final class CompactTreeTests: XCTestCase {
    private func node(
        _ ref: String, _ type: String, id: String = "", label: String = "", value: String? = nil,
        frame: Frame = Frame(x: 1, y: 2, width: 30, height: 40), enabled: Bool = true, selected: Bool = false,
        _ children: [ElementNode]? = []
    ) -> ElementNode {
        ElementNode(
            type: type, identifier: id, label: label, title: "", value: value, placeholder: nil, enabled: enabled,
            selected: selected, frame: frame, children: children, ref: ref)
    }

    private lazy var tree = node(
        "e1", "application", label: "App",
        [
            node(
                "e2", "other",
                [
                    node(
                        "e3", "button", id: "route", label: "Route Info",
                        value: #"{ "selected" : "true", "available" : "true" }"#,
                        frame: Frame(x: 77.4, y: 79.5, width: 93, height: 28),
                        selected: true, [node("e4", "staticText", label: "Route Info")]),
                    node("e5", "staticText", label: "Hidden", frame: Frame(x: 0, y: 0, width: 0, height: 0)),
                    node("e6", "textField", id: "email", enabled: false),
                ]),
            node("e7", "keyboard", [node("e8", "key", label: "q")]),
        ])

    /// UIKit labels a spinning indicator "In progress". One with an empty
    /// frame has stopped and hidden, and must not hold the screen unsettled.
    func testAShownActivityIndicatorMeansTheScreenLoads() {
        let spinner = node("e2", "activityIndicator", label: "In progress", value: "1")
        let hidden = node(
            "e2", "activityIndicator", label: "In progress", frame: Frame(x: 0, y: 0, width: 0, height: 0))
        XCTAssertTrue(CompactTree.showsActivity(CompactTree.entries(node("e1", "application", [spinner])).entries))
        XCTAssertFalse(CompactTree.showsActivity(CompactTree.entries(node("e1", "application", [hidden])).entries))
    }

    func testALineHoldsWhatAnAgentTargetsAndLeavesOutNoise() {
        XCTAssertEqual(
            CompactTree.render(tree).lines,
            [
                #"e1 application "App" @1,2,30x40"#,
                #" e3 button "Route Info" #route ={"available":"true","selected":"true"} @77,80,93x28 selected"#,
                " e6 textField #email @1,2,30x40 disabled",
                " e7 keyboard @1,2,30x40",
            ])
    }

    /// A cell's children report its actions as their own, which would repeat
    /// the list on every line of the row. A name with a space keeps its quotes.
    func testActionsShowOnceForARowAndQuoteNamesWithSpaces() {
        var row = node(
            "e2", "cell", label: "Milk",
            [node("e3", "button", label: "Circle"), node("e4", "button", label: "Info")])
        row.actions = ["Delete", "Show Details"]
        row.children?[0].actions = row.actions
        row.children?[1].actions = ["Flag"]
        XCTAssertEqual(
            CompactTree.render(node("e1", "application", label: "App", [row])).lines,
            [
                #"e1 application "App" @1,2,30x40"#,
                #" e2 cell "Milk" @1,2,30x40 actions=Delete,"Show Details""#,
                #"  e3 button "Circle" @1,2,30x40"#,
                #"  e4 button "Info" @1,2,30x40 actions=Flag"#,
            ])
    }

    func testFiltersKeepInteractiveElementsASubtreeOrAFewLines() {
        XCTAssertEqual(CompactTree.render(tree, filter: TreeFilter(interactiveOnly: true)).lines.count, 3)
        XCTAssertEqual(
            CompactTree.render(tree, filter: TreeFilter(root: "e6")).lines, ["e6 textField #email @1,2,30x40 disabled"])
        let limited = CompactTree.render(tree, filter: TreeFilter(maxElements: 1))
        XCTAssertEqual(limited.lines.count, 1)
        XCTAssertEqual(limited.omitted, 3)
        XCTAssertTrue(CompactTree.text(tree, filter: TreeFilter(maxElements: 1)).hasSuffix("… 3 more elements"))
    }

    private func entries(_ children: [ElementNode]) -> [CompactTree.Entry] {
        CompactTree.entries(node("e1", "application", label: "App", children)).entries
    }

    private func button(_ ref: String, y: Double = 0, value: String? = nil, selected: Bool = false) -> ElementNode {
        node(
            ref, "button", id: "id-\(ref)", label: "B \(ref)", value: value,
            frame: Frame(x: 0, y: y, width: 10, height: 10),
            selected: selected)
    }

    /// A toggle changes one element's attributes: one line names the element
    /// and each change, where a line diff gave a removed and an added line.
    func testAChangedElementIsOneLineWithItsChanges() {
        let before = entries([button("e2", value: #"{"on":"false"}"#), button("e3")])
        let after = entries([button("e2", value: #"{"on":"true"}"#, selected: true), button("e3")])

        XCTAssertEqual(
            CompactTree.changes(from: before, to: after, settled: true, limit: 10),
            ScreenChanges(
                added: [],
                changed: [#"e2 button "B e2" #id-e2: value.on "false"→"true", selected false→true"#],
                removed: [], settled: true))
    }

    func testALongTextValueShowsFromShortlyBeforeWhereTheTextsPart() {
        let prefix = String(repeating: "x", count: 60)
        let changes = CompactTree.changes(
            from: entries([button("e2", value: prefix + " old")]), to: entries([button("e2", value: prefix + " new")]),
            settled: true, limit: 10)
        XCTAssertEqual(changes.changed, [#"e2 button "B e2" #id-e2: value …xxxxxxxxx old"→…xxxxxxxxx new""#])
    }

    /// A scroll moves many elements by the same offset: they share a line.
    /// Offsets a rounded point apart count as one. Fewer than three keep
    /// their own lines.
    func testElementsThatMovedTogetherShareALine() {
        let before = entries([button("e2", y: 100), button("e3", y: 120), button("e4", y: 140), button("e5", y: 300)])
        let after = entries([button("e2", y: 50), button("e3", y: 71), button("e4", y: 90), button("e5", y: 280)])

        XCTAssertEqual(
            CompactTree.changes(from: before, to: after, settled: true, limit: 10).changed,
            ["moved 0,-50: e2 e3 e4", #"e5 button "B e5" #id-e5: @0,300,10x10→0,280,10x10"#])
    }

    func testNewElementsComeAsLinesAndGoneOnesAsRefs() {
        let before = entries([button("e2"), button("e3")])
        let after = entries([button("e2"), button("e9", y: 20)])

        let changes = CompactTree.changes(from: before, to: after, settled: false, limit: 10)
        XCTAssertEqual(changes.added, [#"e9 button "B e9" #id-e9 @0,20,10x10"#])
        XCTAssertEqual(changes.removed, ["e3"])
        XCTAssertEqual(changes.changed, [])
    }

    /// A moving ownship changes in every snapshot and leads the list, ahead
    /// of a clock that changed once and a toast that came and went. Fails if
    /// the list compares only the first and last snapshots, which drops the
    /// toast, or keeps elements in tree order.
    func testAnUnsettledWaitNamesWhatKeptChangingMostOftenFirst() {
        let clock = { (time: String) in self.node("e3", "staticText", id: "clock", label: time) }
        let ownship = { (x: Double) in
            self.node("e9", "image", id: "ownship", frame: Frame(x: x, y: 50, width: 20, height: 20))
        }
        let toast = node("e5", "staticText", label: "Saved")
        let spinner = node("e6", "activityIndicator", label: "In progress")
        let snapshots = [
            entries([clock("1200Z"), ownship(100)]), entries([clock("1201Z"), ownship(102), toast]),
            entries([clock("1201Z"), ownship(104)]), entries([clock("1201Z"), ownship(106), spinner]),
        ]

        let unsettled = CompactTree.unsettled(snapshots, limit: 3)
        XCTAssertEqual(
            unsettled.changing,
            [
                #"e9 image #ownship: frame"#, #"e5 staticText "Saved": added, removed"#,
                #"e3 staticText "1201Z" #clock: label"#,
            ])
        XCTAssertEqual(unsettled.omitted, 1)
        XCTAssertTrue(unsettled.activityIndicator)
    }

    /// An element whose every attribute changed names each of them. Fails
    /// when Entry gains a field that the unsettled list does not name.
    func testAnUnsettledChangeNamesEveryAttributeOfAnEntry() throws {
        let before = try XCTUnwrap(entries([node("e2", "button")]).last)
        var after = before
        after.depth += 1
        after.type = "link"
        after.label = "L"
        after.identifier = "id"
        after.value = "1"
        after.placeholder = "P"
        after.frame.x += 5
        after.enabled.toggle()
        after.selected.toggle()
        after.actions = ["Delete"]

        let changing = try XCTUnwrap(CompactTree.unsettled([[before], [after]], limit: 1).changing.first)
        let named = try XCTUnwrap(changing.components(separatedBy: ": ").last).components(separatedBy: ", ")
        let fields = Mirror(reflecting: before).children.compactMap(\.label).filter { $0 != "ref" }
        XCTAssertEqual(Set(named), Set(fields))
    }

    /// FliteDeckPro's APP button opened a chart list over the map: a diff
    /// of 156 lines that the limit cut. The changes are the screen instead,
    /// without the rows scrolled out of the list. XCTest placed the texts of
    /// rows below the list at the list's top.
    func testAnActionThatAddsMostOfTheTreeReturnsTheScreen() {
        let map = (2..<6).map { button("e\($0)", y: Double($0) * 20) }
        let rows = (10..<20).map { index in
            let y = Double(index - 10) * 100
            return node(
                "e\(index)", "cell", id: "row\(index)", frame: Frame(x: 80, y: y, width: 280, height: 100),
                [
                    node(
                        "e\(index + 100)", "staticText", label: "Chart \(index)",
                        frame: Frame(x: 95, y: index < 17 ? y + 10 : 110, width: 200, height: 18))
                ])
        }
        let list = node("e7", "table", id: "list", frame: Frame(x: 80, y: 100, width: 280, height: 600), rows)
        let screen = Frame(x: 0, y: 0, width: 1194, height: 834)
        let before = CompactTree.entries(node("e1", "application", frame: screen, map)).entries
        let after = CompactTree.entries(node("e1", "application", frame: screen, map + [list])).entries

        let changes = CompactTree.changes(from: before, to: after, settled: true, limit: 120)
        XCTAssertEqual(changes.screen?.count, 1 + map.count + 1 + 6 * 2)
        XCTAssertEqual(changes.screen?[6], #"  e11 cell #row11 @80,100,280x100"#)
        XCTAssertEqual(changes.screen?.last, #"   e116 staticText "Chart 16" @95,610,200x18"#)
        XCTAssertEqual(changes.removedCount, 0)
        XCTAssertNil(changes.omitted)
        XCTAssertFalse(changes.isEmpty)
    }

    /// A new screen's removed elements are of no use to an agent: they are
    /// counted. Without a snapshot before, every element is new.
    func testAnActionThatRemovesMostOfTheTreeCountsWhatWentAndCutsTheScreen() {
        let before = entries((2..<12).map { button("e\($0)") })
        let after = entries([button("e2"), button("e3"), button("e4"), button("e30"), button("e31")])

        let changes = CompactTree.changes(from: before, to: after, settled: true, limit: 4)
        XCTAssertEqual(changes.removedCount, 7)
        XCTAssertEqual(changes.screen?.count, 4)
        XCTAssertEqual(changes.omitted, 2)
        XCTAssertEqual(changes.added, [])
        XCTAssertNotNil(CompactTree.changes(from: nil, to: after, settled: true, limit: 10).screen)
    }

    /// A screen replaces the diff, so its JSON has no empty diff lists.
    func testAScreenEncodesWithoutTheDiffAndDecodesBack() throws {
        let changes = ScreenChanges(screen: ["e1 application"], removedCount: 3, settled: true, omitted: 1)
        let data = try JSONEncoder().encode(changes)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["screen", "removedCount", "settled", "omitted"])
        XCTAssertEqual(try JSONDecoder().decode(ScreenChanges.self, from: data), changes)
    }

    /// The pixels inside these frames are what the changes describe: a
    /// moved element's old place changed as much as its new one.
    func testChangedFramesAreTheNewTheGoneAndBothPlacesOfTheChanged() {
        let before = entries([button("e2"), button("e3", y: 20), button("e4", y: 40)])
        let after = entries([button("e2"), button("e3", y: 30), button("e9", y: 60)])

        XCTAssertEqual(
            CompactTree.changedFrames(from: before, to: after).frames.map(\.y).sorted(), [20, 30, 40, 60])
    }

    /// Settings' keyboard came with an input view that holds it and its
    /// shortcut bar. A new row elsewhere is not the keyboard's.
    func testTheKeyboardsFramesAreTheKeyboardAndTheNewElementsThatHoldIt() {
        let before = entries([button("e2")])
        let after = entries([
            button("e2"), button("e9", y: 100),
            node("e3", "other", id: "inputView", frame: Frame(x: 0, y: 406, width: 1194, height: 428)),
            node("e4", "keyboard", frame: Frame(x: 0, y: 461, width: 1194, height: 370)),
        ])

        XCTAssertEqual(CompactTree.changedFrames(from: before, to: after).keyboard.map(\.y), [406, 461])
        XCTAssertEqual(CompactTree.changedFrames(from: after, to: before).keyboard.map(\.y), [406, 461])
    }

    func testOverTheLimitNewElementsKeepHalfTheRoom() {
        let before = entries((2..<22).map { button("e\($0)", y: Double($0) * 20) })
        let after = entries(
            (2..<4).map { button("e\($0)", y: Double($0) * 20, selected: true) }
                + (4..<16).map { button("e\($0)", y: Double($0) * 20) } + (30..<40).map { button("e\($0)") })

        let changes = CompactTree.changes(from: before, to: after, settled: true, limit: 8)
        XCTAssertNil(changes.screen)
        XCTAssertEqual(changes.added.count, 4)
        XCTAssertEqual(changes.changed.count, 2)
        XCTAssertEqual(changes.removed.count, 2)
        XCTAssertEqual(changes.omitted, 10)
    }

    func testRepeatedLogLinesFoldIntoTheFirstWithACount() {
        let line = LogLine(time: "1", level: "Error", subsystem: nil, category: nil, message: "boom")
        var later = line
        later.time = "2"
        let other = LogLine(time: "3", level: "Fault", subsystem: nil, category: nil, message: "boom")

        let folded = LogLine.folded([line, other, later])

        XCTAssertEqual(folded.map(\.time), ["1", "3"])
        XCTAssertEqual(folded.map(\.count), [2, nil])
    }

    func testLogLinesThatDifferOnlyInAddressesFold() {
        let message = { (address: String) in
            "Failed to read pattern library data: NSUnderlyingError=\(address) {Error Domain=NSPOSIXErrorDomain Code=2}"
        }
        let first = LogLine(time: "1", level: "Error", subsystem: nil, category: nil, message: message("0x117ab2610"))
        let second = LogLine(time: "2", level: "Error", subsystem: nil, category: nil, message: message("0x1185ad110"))

        XCTAssertEqual(LogLine.folded([first, second]).map(\.count), [2])
    }
}
