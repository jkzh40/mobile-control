import MobileControlKit
import XCTest

final class SliderTrackTests: XCTestCase {
    /// Settings' brightness slider: a track from 462.5 to 755.5 in a frame
    /// 35 points high, whose thumb stops half a thumb inside the ends.
    private let track = SliderTrack(
        minimum: Point(x: 462.5, y: 167), maximum: Point(x: 755.5, y: 167), thickness: 35)

    func testTheThumbStopsHalfAThumbInsideTheTrack() {
        XCTAssertEqual(track.thumb(at: 0).x, 480, accuracy: 1e-9)
        XCTAssertEqual(track.thumb(at: 1).x, 738, accuracy: 1e-9)
    }

    /// The finger turns away from the target before it moves toward it, so
    /// the slider follows it on the way to the lift.
    func testAFingerPathTurnsAwayFromTheTarget() {
        XCTAssertEqual(
            track.fingerPath(from: 0.5, toward: 0.8, moving: 80, lead: 25).map { $0.x.rounded() }, [609, 584, 689])
        XCTAssertEqual(
            track.fingerPath(from: 0.5, toward: 0.2, moving: -80, lead: 25).map { $0.x.rounded() }, [609, 634, 529])
    }

    func testAVerticalTrackMovesTheFingerAlongIt() {
        let vertical = SliderTrack(minimum: Point(x: 50, y: 300), maximum: Point(x: 50, y: 100), thickness: 20)
        XCTAssertEqual(
            vertical.fingerPath(from: 0, toward: 1, moving: 40, lead: 10).map { [$0.x, $0.y.rounded()] },
            [[50, 290], [50, 300], [50, 250]])
    }
}
