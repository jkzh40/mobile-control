import Foundation

/// A slider's track on the screen, and the finger paths that move its thumb.
///
/// The thumb follows the finger along the whole track: on Settings'
/// brightness slider, a finger that moved a tenth of the track's length
/// moved the position by 0.1, though the thumb's centre stops half a thumb
/// inside the track's ends.
public struct SliderTrack: Sendable, Equatable {
    /// Where the track starts and ends, as the slider reports them.
    public var minimum: Point
    public var maximum: Point
    /// How far inside the track's ends the thumb's centre stops: half the
    /// thumb, which is as thick as the slider's frame.
    public var thumbInset: Double

    /// thickness is the slider frame's smaller side.
    public init(minimum: Point, maximum: Point, thickness: Double) {
        self.minimum = minimum
        self.maximum = maximum
        thumbInset = min(thickness / 2, hypot(maximum.x - minimum.x, maximum.y - minimum.y) / 4)
    }

    public var length: Double { hypot(maximum.x - minimum.x, maximum.y - minimum.y) }

    /// The point points along the track from start, toward maximum when
    /// points is positive.
    private func moved(_ start: Point, by points: Double) -> Point {
        let fraction = points / length
        return Point(
            x: start.x + (maximum.x - minimum.x) * fraction, y: start.y + (maximum.y - minimum.y) * fraction)
    }

    /// The thumb's centre at a position from 0 to 1. A track of length 0
    /// has no positions.
    public func thumb(at position: Double) -> Point {
        moved(minimum, by: thumbInset + position * (length - 2 * thumbInset))
    }

    /// The finger's points for a slide toward target: a press on the thumb
    /// at start, a turn lead points away from target, and the lift points
    /// along the track from the press. A slider moves its thumb only once
    /// the finger has moved some way, so after the turn the thumb follows
    /// the finger the whole way to the lift.
    public func fingerPath(from start: Double, toward target: Double, moving points: Double, lead: Double)
        -> [Point]
    {
        let press = thumb(at: start)
        return [press, moved(press, by: target >= start ? -lead : lead), moved(press, by: points)]
    }
}
