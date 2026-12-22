import Foundation

/// How the screen changed after an action where the tree's changes do not
/// explain it, such as a chart that a pinch zoomed or a map that moved. The
/// runner compares a capture before the action with one after its changes
/// settled.
public struct PixelChange: Codable, Sendable, Equatable {
    /// A cell changes when its grey value moves by this much from 0 to 255.
    /// JPEG noise stays under it.
    public static let cellDifference = 12
    /// The share of the screen's cells that must change outside the
    /// elements' frames. FliteDeckPro's pulsing position on its map changed
    /// 0.6 to 0.7 % on an iPad Pro.
    public static let minimumShare = 0.01
    /// The largest share of the screen an element covers and still explains
    /// the pixels in its frame. A larger one, such as a chart's PDF view or
    /// a map, holds content that the tree does not describe. A keyboard that
    /// showed or hid explains its frame whatever its size: an iPad Pro's
    /// covers 44 % of the screen.
    public static let largestExplaining = 0.25
    /// The longest the capture before an action waits for the screen to hold
    /// still after a step that switched apps or turned the screen. Settings
    /// came forward over FliteDeckPro on an iPad Pro while its first tap read
    /// the app, and the capture before it showed the switch.
    public static let stillTimeout = 1.0
    /// The JPEG quality of the captures, the frames stream's.
    public static let quality = FrameRequest.defaultQuality

    /// The bounds of the changed cells outside the frames, in points of the
    /// upright screen. The whole screen when they cover more than half of it.
    public var region: Frame
    /// The share of the screen's cells that changed outside the frames.
    public var share: Double
    /// From the runner, the screen after the action as an upright-tagged
    /// JPEG. The Mac writes its region to a file and leaves it out.
    public var screen: Artifact?
    /// The path of the region's JPEG.
    public var image: String?

    public init(region: Frame, share: Double, screen: Artifact? = nil) {
        self.region = region
        self.share = share
        self.screen = screen
    }

    /// The change from before to after outside the frames of explained
    /// that cover at most largestExplaining of the screen, and outside the
    /// keyboard's frames. Frames are in points on an upright screen of size
    /// points. Nil when too few cells changed there to count.
    public static func unexplained(
        before: PixelGrid, after: PixelGrid, explained: [Frame], keyboard: [Frame] = [],
        screen size: (width: Double, height: Double)
    ) -> PixelChange? {
        let side = PixelGrid.side
        let cellWidth = size.width / Double(side)
        let cellHeight = size.height / Double(side)
        let explaining =
            explained.filter { frame in
                let width = min(frame.x + frame.width, size.width) - max(frame.x, 0)
                let height = min(frame.y + frame.height, size.height) - max(frame.y, 0)
                return max(0, width) * max(0, height) <= largestExplaining * size.width * size.height
            } + keyboard
        func explains(_ frame: Frame, _ column: Int, _ row: Int) -> Bool {
            let x = Double(column) * cellWidth
            let y = Double(row) * cellHeight
            return frame.x < x + cellWidth && x < frame.x + frame.width && frame.y < y + cellHeight
                && y < frame.y + frame.height
        }
        var count = 0
        var (left, top, right, bottom) = (side, side, 0, 0)
        for index in after.changedCells(from: before) {
            let (column, row) = (index % side, index / side)
            guard !explaining.contains(where: { explains($0, column, row) }) else { continue }
            count += 1
            (left, top) = (min(left, column), min(top, row))
            (right, bottom) = (max(right, column + 1), max(bottom, row + 1))
        }
        let share = Double(count) / Double(side * side)
        guard share >= minimumShare else { return nil }
        var region = Frame(
            x: Double(left) * cellWidth, y: Double(top) * cellHeight, width: Double(right - left) * cellWidth,
            height: Double(bottom - top) * cellHeight)
        if (right - left) * (bottom - top) * 2 > side * side {
            region = Frame(x: 0, y: 0, width: size.width, height: size.height)
        }
        return PixelChange(region: region, share: (share * 1000).rounded() / 1000)
    }
}

/// A screen capture in small: side by side grey values from 0 to 255, row
/// by row from the top of the upright screen.
public struct PixelGrid: Equatable, Sendable {
    public static let side = 64

    public let values: [UInt8]

    /// The indices of the cells whose grey moved by PixelChange's
    /// cellDifference or more from other.
    public func changedCells(from other: PixelGrid) -> [Int] {
        values.indices.filter { abs(Int(values[$0]) - Int(other.values[$0])) >= PixelChange.cellDifference }
    }

    /// Whether fewer cells changed from other than PixelChange counts.
    public func isStill(since other: PixelGrid) -> Bool {
        Double(changedCells(from: other).count) / Double(values.count) < PixelChange.minimumShare
    }

    /// panel holds the capture's values in the panel's layout, which
    /// orientation turns upright as its EXIF tag does.
    public init(panel: [UInt8], orientation: ScreenOrientation) {
        let side = Self.side
        precondition(panel.count == side * side, "a grid has 64 by 64 values")
        let last = side - 1
        values = (0..<side * side).map { index in
            let (x, y) = (index % side, index / side)
            let (panelX, panelY) =
                switch orientation {
                case .portrait: (x, y)
                case .portraitUpsideDown: (last - x, last - y)
                case .landscapeLeft: (y, last - x)
                case .landscapeRight: (last - y, x)
                }
            return panel[panelY * side + panelX]
        }
    }
}
