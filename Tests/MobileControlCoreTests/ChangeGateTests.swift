import MobileControlKit
import XCTest

@testable import MobileControlCore

final class ChangeGateTests: XCTestCase {
    private let side = FrameSignature.side

    private func screen(_ value: UInt8, orientation: ScreenOrientation = .portrait) -> FrameSignature {
        FrameSignature(pixels: [UInt8](repeating: value, count: side * side), orientation: orientation)
    }

    /// value everywhere, and spot in one 8 by 8 cell.
    private func screen(_ value: UInt8, spot: UInt8) -> FrameSignature {
        var pixels = [UInt8](repeating: value, count: side * side)
        for y in 0..<FrameSignature.cell {
            for x in 0..<FrameSignature.cell { pixels[y * side + x] = spot }
        }
        return FrameSignature(pixels: pixels, orientation: .portrait)
    }

    func testTheFirstFrameIsTakenOnceTheScreenSettles() {
        var gate = ChangeGate()

        XCTAssertNil(gate.frame(screen(10), sequence: 1, at: 0))
        XCTAssertNil(gate.tick(at: 0.2))
        let decision = gate.tick(at: 0.31)

        XCTAssertEqual(decision?.sequence, 1)
        XCTAssertEqual(decision?.settled, true)
        XCTAssertNil(decision?.change)
        XCTAssertNil(gate.tick(at: 5), "a still screen takes no second scene")
    }

    /// Without coalescing, an animation would be read once per frame.
    func testABurstOfChangesBecomesOneSceneOfItsLastFrame() {
        var gate = ChangeGate()
        _ = gate.frame(screen(10), sequence: 1, at: 0)
        _ = gate.tick(at: 0.5)

        for (index, value) in [40, 70, 100, 130].enumerated() {
            XCTAssertNil(gate.frame(screen(UInt8(value)), sequence: index + 2, at: 1 + Double(index) * 0.05))
        }
        XCTAssertNil(gate.tick(at: 1.4))
        let decision = gate.tick(at: 1.5)

        XCTAssertEqual(decision?.sequence, 5)
        XCTAssertEqual(decision?.firstSequence, 2)
        XCTAssertEqual(decision?.coalesced, 4)
        XCTAssertEqual(decision?.change?.mean ?? 0, 120, accuracy: 0.01)
    }

    func testAScreenThatKeepsChangingIsTakenAtTheLongestWait() {
        var gate = ChangeGate()
        _ = gate.frame(screen(0), sequence: 1, at: 0)
        _ = gate.tick(at: 0.5)

        var decision: ChangeGate.Decision?
        var time = 1.0
        var sequence = 2
        while decision == nil, time < 4 {
            decision = gate.frame(screen(UInt8(sequence * 3 % 250)), sequence: sequence, at: time)
            time += 0.1
            sequence += 1
        }

        XCTAssertEqual(decision?.settled, false)
        XCTAssertEqual(decision?.waited ?? 0, 2, accuracy: 0.11)
    }

    /// A change confined to one cell, such as a badge, counts; noise spread
    /// thinly over the screen does not.
    func testALocalChangeCountsAndNoiseDoesNot() {
        var gate = ChangeGate()
        _ = gate.frame(screen(100), sequence: 1, at: 0)
        _ = gate.tick(at: 0.5)

        _ = gate.frame(screen(101), sequence: 2, at: 1)
        XCTAssertNil(gate.tick(at: 2), "a mean change of 1 is noise")

        _ = gate.frame(screen(100, spot: 200), sequence: 3, at: 3)
        let decision = gate.tick(at: 3.5)
        XCTAssertEqual(decision?.sequence, 3)
        XCTAssertLessThan(decision?.change?.mean ?? 99, 2)
        XCTAssertEqual(decision?.change?.cell ?? 0, 100, accuracy: 0.01)
    }

    func testAFlickerThatComesBackTakesNoScene() {
        var gate = ChangeGate()
        _ = gate.frame(screen(50), sequence: 1, at: 0)
        _ = gate.tick(at: 0.5)

        _ = gate.frame(screen(200), sequence: 2, at: 1)
        _ = gate.frame(screen(50), sequence: 3, at: 1.05)

        XCTAssertNil(gate.tick(at: 2))
    }

    /// The interface can turn after its pixels stop changing.
    func testATurnAloneCounts() {
        var gate = ChangeGate()
        _ = gate.frame(screen(50), sequence: 1, at: 0)
        _ = gate.tick(at: 0.5)

        _ = gate.frame(screen(50, orientation: .landscapeLeft), sequence: 2, at: 1)
        let decision = gate.tick(at: 1.5)

        XCTAssertEqual(decision?.sequence, 2)
        XCTAssertEqual(decision?.change?.turned, true)
    }

    /// Fails if the gate stops telling frames that match the last scene from
    /// frames that change it, which a watch's totals report.
    func testTheGateCountsUnchangedFramesAndDecisions() {
        var gate = ChangeGate()
        _ = gate.frame(screen(10), sequence: 1, at: 0)
        _ = gate.tick(at: 0.5)
        _ = gate.frame(screen(10), sequence: 2, at: 1)
        _ = gate.frame(screen(11), sequence: 3, at: 1.1)
        _ = gate.tick(at: 2)
        _ = gate.frame(screen(90), sequence: 4, at: 3)
        _ = gate.frame(screen(90), sequence: 5, at: 3.1)
        _ = gate.tick(at: 4)

        XCTAssertEqual(gate.unchanged, 2)
        XCTAssertEqual(gate.decisions, 2)
    }
}
