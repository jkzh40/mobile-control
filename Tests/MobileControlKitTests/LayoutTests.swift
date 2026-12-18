import Foundation
import XCTest

@testable import MobileControlKit

final class LayoutTests: XCTestCase {
    /// A tree and the OCR of its screenshot, recorded on an 11-inch iPad Pro.
    private struct Recorded: Decodable {
        let scale: Double
        let tree: ElementNode
        let text: [MobileVisionElement]
    }

    private func recorded(_ name: String) throws -> Recorded {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).json")
        return try JSONDecoder().decode(Recorded.self, from: Data(contentsOf: file))
    }

    private func node(
        _ type: String, _ label: String = "", ref: String, _ frame: (Double, Double, Double, Double),
        placeholder: String? = nil, children: [ElementNode] = []
    ) -> ElementNode {
        ElementNode(
            type: type, identifier: "", label: label, title: "", value: nil, placeholder: placeholder, enabled: true,
            selected: false, frame: Frame(x: frame.0, y: frame.1, width: frame.2, height: frame.3),
            children: children, ref: ref)
    }

    private func screen(_ children: [ElementNode]) -> ElementNode {
        node("application", ref: "e1", (0, 0, 400, 800), children: children)
    }

    private func line(_ text: String, points frame: (Double, Double, Double, Double), scale: Double = 2)
        -> MobileVisionElement
    {
        let pixels = Frame(x: frame.0 * scale, y: frame.1 * scale, width: frame.2 * scale, height: frame.3 * scale)
        return MobileVisionElement(
            id: "text", kind: .text, label: text, confidence: 1, frame: pixels, normalizedFrame: pixels,
            sources: ["visionText"])
    }

    /// Clock's timer in German at double length and the largest standard
    /// text size. OCR reads each row's title and cut value as one line, and
    /// the description field draws its placeholder past its 61 pt frame.
    /// Fails if a cut text is pinned on the element under the line's centre,
    /// or if the row's chevron after the ellipsis hides it.
    func testCutTextsInClockAreFoundOnTheElementsThatHoldThem() throws {
        let clock = try recorded("layout-clock-de-double-xxxl")
        let report = LayoutChecks.check(clock.tree, text: clock.text, scale: clock.scale)
        XCTAssertEqual(report.findings.map(\.kind), [.truncated, .truncated])
        XCTAssertEqual(report.findings.map { $0.elements[0].type }, ["textField", "staticText"])
        XCTAssertEqual(report.findings[0].elements[0].placeholder, "Timer Timer")
        XCTAssertEqual(report.findings[1].elements[0].label, "system:Radial system:Radial")
        XCTAssertEqual(report.findings[1].shown, "Ton Ton system:Radial system:... ›")
    }

    /// Settings' General in German at double length wraps every text. Its
    /// supervision link ends in an ellipsis of its own, the sidebar's last
    /// row runs off the bottom of its list, and the search field holds two
    /// dictation buttons of the same frame. Fails if any of them counts as
    /// a finding.
    func testSettingsInGermanAtDoubleLengthHasNoFindings() throws {
        let settings = try recorded("layout-settings-de-double")
        let report = LayoutChecks.check(settings.tree, text: settings.text, scale: settings.scale)
        XCTAssertEqual(report.findings.map(\.description), [])
        XCTAssertGreaterThan(report.textsChecked, 30)
        XCTAssertGreaterThan(report.elementsChecked, 50)
    }

    /// Fails if a label that OCR shows only the start of passes, or if OCR's
    /// misreading of a whole label, another text over it, or a label that
    /// runs off the screen fails.
    func testALabelShowingOnlyItsStartIsTruncated() {
        func findings(_ shown: String, labelAt y: Double = 100) -> [LayoutFinding] {
            let label = node("staticText", "Persönlicher Hotspot", ref: "e2", (20, y, 120, 40))
            return LayoutChecks.check(screen([label]), text: [line(shown, points: (20, y + 2, 100, 16))], scale: 2)
                .findings
        }
        XCTAssertEqual(findings("Persönlicher Hot").map(\.kind), [.truncated])
        XCTAssertEqual(findings("Personlicher Hotspot"), [])
        XCTAssertEqual(findings("Persönlicher Hotspot Persönlicher"), [])
        XCTAssertEqual(findings("Abbrechen"), [])
        XCTAssertEqual(findings("Persönlicher", labelAt: 780), [])
    }

    /// Fails if controls that intersect pass, or if a control inside
    /// another, controls that scroll apart, or ignored controls fail.
    func testOverlapsCountBetweenControlsThatScrollTogether() {
        let tree = screen([
            node("button", "Speichern", ref: "e2", (300, 40, 80, 44)),
            node("button", "Bearbeiten", ref: "e3", (240, 40, 80, 44)),
            node(
                "searchField", "Suchen", ref: "e4", (20, 100, 360, 44),
                children: [node("button", "Löschen", ref: "e5", (340, 110, 24, 24))]),
            node(
                "table", ref: "e6", (0, 0, 400, 800),
                children: [
                    node(
                        "cell", ref: "e7", (0, 30, 400, 60),
                        children: [node("switch", "WLAN", ref: "e8", (330, 40, 51, 31))])
                ]),
        ])
        let report = LayoutChecks.check(tree, text: [], scale: 2)
        XCTAssertEqual(report.findings.map(\.kind), [.overlap])
        XCTAssertEqual(report.findings.first?.elements.map(\.ref), ["e2", "e3"])
        let ignoring = LayoutChecks.check(tree, text: [], scale: 2, ignoring: [ElementSelector(label: "Speichern")])
        XCTAssertEqual(ignoring.findings, [])
    }

    /// Fails if a control outside any scrolling element that crosses an
    /// edge passes, or if a row of a list below the screen or a control
    /// wholly off the screen fails.
    func testControlsCrossingTheScreensEdgesAreOffScreen() {
        let tree = screen([
            node("button", "Weiter zur nächsten Seite", ref: "e2", (300, 740, 140, 44)),
            node("button", "Seitenleiste", ref: "e3", (-320, 40, 300, 44)),
            node(
                "collectionView", ref: "e4", (0, 0, 400, 800),
                children: [node("cell", "Hintergrundaktualisierung", ref: "e5", (0, 760, 400, 76))]),
        ])
        let report = LayoutChecks.check(tree, text: [], scale: 2)
        XCTAssertEqual(report.findings.map(\.kind), [.offScreen])
        XCTAssertEqual(report.findings.first?.elements.map(\.ref), ["e2"])
        XCTAssertEqual(report.findings.first?.edges, ["right"])
    }
}
