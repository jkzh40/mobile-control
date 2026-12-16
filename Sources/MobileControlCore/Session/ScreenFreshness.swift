import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision

/// Whether the screen still shows, where a step's fingers press, what the
/// screenshot its coordinates were read from showed.
enum ScreenFreshness {
    /// A patch's mean grey difference, from 0 to 255, that counts as a change.
    /// On an iPad Pro, iPadOS 27.2.1: a 1024 px JPEG of a still screen
    /// against its PNG stayed at 5 or under, and the status bar's change after
    /// a scroll at 7.3. Text in a list scrolled by 28 points scored 14.5 and
    /// more. A blank part of a moved row scored 9.3, under the threshold.
    static let threshold = 10.0

    /// Where a finger presses, as the step gives it.
    struct Touch: Equatable {
        let point: Point
        let space: CoordinateSpace
    }

    /// A touch whose patch changed, and by how much.
    struct Change: Equatable {
        let touch: Touch
        let difference: Double
    }

    /// The points where command's fingers press: a tap's, a drag's start,
    /// and each finger's first sample.
    static func touches(of command: Command) -> [Touch] {
        switch command {
        case .tapAt(let point, let space): [Touch(point: point, space: space)]
        case .drag(let drag): [Touch(point: drag.start, space: drag.space)]
        case .gesture(let gesture):
            gesture.touches.compactMap { $0.first }.map { Touch(point: Point(x: $0.x, y: $0.y), space: gesture.space) }
        default: []
        }
    }

    /// touch's point from 0 to 1 across now, a full upright screenshot with
    /// scale pixels per point. Points and normalized coordinates count from
    /// the screen's top-left, as they do from an app that fills the screen.
    static func normalized(_ touch: Touch, in now: CGImage, scale: Double) -> Point {
        let width = Double(now.width)
        let height = Double(now.height)
        return switch touch.space {
        case .normalized: touch.point
        case .pixels: Point(x: touch.point.x / width, y: touch.point.y / height)
        case .points: Point(x: touch.point.x * scale / width, y: touch.point.y * scale / height)
        }
    }

    /// The first of command's touches whose patch differs between before and
    /// now by the threshold or more. Nil when none does.
    static func change(of command: Command, before: CGImage, now: CGImage, scale: Double) -> Change? {
        for touch in touches(of: command) {
            let difference = PatchComparator.difference(
                before, now, around: normalized(touch, in: now, scale: scale))
            if difference >= threshold { return Change(touch: touch, difference: difference) }
        }
        return nil
    }
}
