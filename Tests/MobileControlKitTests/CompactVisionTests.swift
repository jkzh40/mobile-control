import Foundation
import XCTest

@testable import MobileControlKit

final class CompactVisionTests: XCTestCase {
    /// An agent taps a match with tapAt in pixels at its centre, and reads
    /// an element's label and box from one line.
    func testAMatchLineGivesItsRankScoreAndCentreInWholePixels() {
        let element = MobileVisionElement(
            id: "text-3", kind: .text, label: "Model Name", confidence: 0.5,
            frame: Frame(x: 852.6, y: 420.2, width: 210.4, height: 41.9),
            normalizedFrame: Frame(x: 0.35, y: 0.25, width: 0.09, height: 0.03), sources: ["visionText"])
        let found = MobileVisionFindResult(
            image: MobileVisionImage(path: "/tmp/shot.png", width: 2388, height: 1668), query: "model name",
            referenceImage: nil, matches: [MobileVisionMatch(rank: 1, score: 0.981, reason: "text", element: element)])

        XCTAssertEqual(
            CompactVision.text(found, overlay: nil),
            """
            image /tmp/shot.png 2388x1668
            query "model name"
            1 score 0.98 center 958,441 text-3 text "Model Name" @853,420,210x42 confidence 0.50
            """)
    }
}
