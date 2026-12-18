import MobileControlKit
import XCTest

final class PixelChangeTests: XCTestCase {
    private let side = PixelGrid.side
    /// A 640 by 640 point screen: each cell is 10 points a side.
    private let screen = (width: 640.0, height: 640.0)

    /// A grey grid with the cells in columns and rows white.
    private func grid(columns: Range<Int> = 0..<0, rows: Range<Int> = 0..<0) -> PixelGrid {
        var values = [UInt8](repeating: 0, count: side * side)
        for row in rows { for column in columns { values[row * side + column] = 255 } }
        return PixelGrid(panel: values, orientation: .portrait)
    }

    /// A chart that a pinch zoomed changes inside no element's frame.
    func testAChangeOutsideTheElementsComesBackWithItsRegion() throws {
        let change = try XCTUnwrap(
            PixelChange.unexplained(
                before: grid(), after: grid(columns: 10..<20, rows: 30..<35),
                explained: [Frame(x: 0, y: 0, width: 50, height: 50)], screen: screen))
        XCTAssertEqual(change.region, Frame(x: 100, y: 300, width: 100, height: 50))
        XCTAssertEqual(change.share, 50.0 / 4096, accuracy: 0.001)
    }

    /// A tap in Settings changes the rows whose elements the tree's changes name.
    func testAChangeInsideAChangedElementComesBackAsNone() {
        XCTAssertNil(
            PixelChange.unexplained(
                before: grid(), after: grid(columns: 10..<20, rows: 30..<35),
                explained: [Frame(x: 95, y: 295, width: 110, height: 60)], screen: screen))
    }

    /// A chart's PDF view changes its frame when the chart zooms, and does
    /// not describe the chart.
    func testAnElementOverAQuarterOfTheScreenExplainsNothing() {
        XCTAssertNotNil(
            PixelChange.unexplained(
                before: grid(), after: grid(columns: 10..<20, rows: 30..<35),
                explained: [Frame(x: -500, y: 0, width: 1000, height: 400)], screen: screen))
    }

    /// Settings' keyboard covers 44 % of an iPad Pro's screen when a tap on
    /// the search field shows it.
    func testAKeyboardOverAQuarterOfTheScreenExplainsItsFrame() {
        XCTAssertNil(
            PixelChange.unexplained(
                before: grid(), after: grid(columns: 0..<64, rows: 30..<64), explained: [],
                keyboard: [Frame(x: 0, y: 300, width: 640, height: 340)], screen: screen))
    }

    /// FliteDeckPro's pulsing position changed 0.6 % of the screen.
    func testAChangeUnderTheMinimumShareComesBackAsNone() {
        XCTAssertNil(
            PixelChange.unexplained(
                before: grid(), after: grid(columns: 10..<15, rows: 30..<35), explained: [], screen: screen))
    }

    func testARegionOverHalfTheScreenComesBackAsTheWholeScreen() throws {
        let change = try XCTUnwrap(
            PixelChange.unexplained(
                before: grid(), after: grid(columns: 0..<2, rows: 0..<64) + grid(columns: 60..<64, rows: 0..<2),
                explained: [], screen: screen))
        XCTAssertEqual(change.region, Frame(x: 0, y: 0, width: 640, height: 640))
    }

    /// The grid turns as the capture's EXIF tag does, so that a cell and an
    /// element's frame name one place on the upright screen.
    func testTheGridTurnsThePanelUpright() {
        var panel = [UInt8](repeating: 0, count: side * side)
        panel[0] = 255
        let last = side - 1
        let corners: [ScreenOrientation: Int] = [
            .portrait: 0, .portraitUpsideDown: last * side + last, .landscapeLeft: last, .landscapeRight: last * side,
        ]
        for (orientation, index) in corners {
            XCTAssertEqual(PixelGrid(panel: panel, orientation: orientation).values[index], 255, "\(orientation)")
        }
    }
}

extension PixelGrid {
    /// The brighter of two grids, cell by cell.
    fileprivate static func + (left: PixelGrid, right: PixelGrid) -> PixelGrid {
        PixelGrid(panel: zip(left.values, right.values).map { max($0, $1) }, orientation: .portrait)
    }
}
