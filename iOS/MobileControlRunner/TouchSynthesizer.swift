import Foundation
import MobileControlKit
import XCTest

/// Turns the app's coordinates into touches. Taps and gestures go through
/// MCEventSynthesis, which takes screen points and skips the interruption
/// check and app lookups of XCUICoordinate's tap, about 0.5 s on a device.
/// XCUICoordinate drives drags.
@MainActor
final class TouchSynthesizer {
    private let app: XCUIApplication
    private let screen: ScreenCapture
    /// Takes the device's uptime as each touch is synthesized.
    private let touched: (TimeInterval) -> Void
    private var corners: (orientation: Int, appFrame: CGRect, origin: CGPoint, right: CGPoint, down: CGPoint)?

    init(app: XCUIApplication, screen: ScreenCapture, touched: @escaping (TimeInterval) -> Void) {
        self.app = app
        self.screen = screen
        self.touched = touched
    }

    func coordinate(_ point: MobileControlKit.Point, space: CoordinateSpace) throws -> XCUICoordinate {
        let offset = try normalized(point, space: space)
        return app.coordinate(withNormalizedOffset: CGVector(dx: offset.x, dy: offset.y))
    }

    /// point as a fraction of the app's width and height, from its top-left.
    func normalized(_ point: MobileControlKit.Point, space: CoordinateSpace) throws -> CGPoint {
        switch space {
        case .points:
            let frame = app.frame
            guard (0...frame.width).contains(point.x), (0...frame.height).contains(point.y) else {
                throw RunnerError("point (\(point.x), \(point.y)) is outside the app's \(frame.width)x\(frame.height)")
            }
            return CGPoint(x: point.x / frame.width, y: point.y / frame.height)
        case .normalized:
            guard (0...1).contains(point.x), (0...1).contains(point.y) else {
                throw RunnerError("normalized coordinates run from 0 to 1")
            }
            return CGPoint(x: point.x, y: point.y)
        case .pixels:
            let size = try pixelSize()
            let width = Double(size.width)
            let height = Double(size.height)
            guard (0...width).contains(point.x), (0...height).contains(point.y) else {
                throw RunnerError("pixel (\(point.x), \(point.y)) is outside the \(width)x\(height) screenshot")
            }
            return CGPoint(x: point.x / width, y: point.y / height)
        }
    }

    /// The centre of frame as a fraction of appFrame, both in the tree's
    /// screen points. Nil when the centre is outside appFrame.
    func centre(of frame: MobileControlKit.Frame, in appFrame: MobileControlKit.Frame) -> CGPoint? {
        let centre = frame.center
        guard frame.width > 0, frame.height > 0, appFrame.contains(centre) else { return nil }
        return CGPoint(x: (centre.x - appFrame.x) / appFrame.width, y: (centre.y - appFrame.y) / appFrame.height)
    }

    /// point in the app's points, as the tree's frames are.
    func appPoint(_ point: MobileControlKit.Point, space: CoordinateSpace) throws -> MobileControlKit.Point {
        let frame = app.frame
        let scale: (x: Double, y: Double)
        switch space {
        case .points: scale = (1, 1)
        case .normalized: scale = (frame.width, frame.height)
        case .pixels:
            let size = try pixelSize()
            scale = (frame.width / Double(size.width), frame.height / Double(size.height))
        }
        let mapped = MobileControlKit.Point(x: frame.minX + point.x * scale.x, y: frame.minY + point.y * scale.y)
        guard frame.contains(CGPoint(x: mapped.x, y: mapped.y)) else {
            throw RunnerError("(\(point.x), \(point.y)) in \(space.rawValue) is outside the app")
        }
        return mapped
    }

    /// The size of an upright screenshot in pixels, in the app's interface orientation.
    private func pixelSize() throws -> CGSize {
        let raw = try MCEventSynthesis.interfaceOrientation(of: app).intValue
        let orientation = try ScreenOrientation(reported: raw)
        return screen.uprightSize(orientation)
    }

    func drag(_ drag: Drag) throws {
        try coordinate(drag.start, space: drag.space).press(
            forDuration: drag.pressSeconds, thenDragTo: try coordinate(drag.end, space: drag.space),
            withVelocity: drag.velocity.xcui, thenHoldForDuration: drag.holdSeconds)
    }

    /// A finger's touch from press to lift.
    static let tapSeconds = 0.05
    /// The time between the taps of a double tap.
    static let doubleTapGap = 0.1

    /// Taps count times at point, a fraction of the app's width and height
    /// from its top-left, each finger down for seconds, between XCTest's idle
    /// waits. appFrame is the app's frame in screen points, as a snapshot or
    /// XCUIApplication reads it.
    func tap(at point: CGPoint, in appFrame: CGRect, count: Int = 1, seconds: TimeInterval = tapSeconds) throws {
        let taps = (0..<count).map { index in
            let start = Double(index) * (seconds + Self.doubleTapGap)
            return [
                TouchSample(x: point.x, y: point.y, t: start),
                TouchSample(x: point.x, y: point.y, t: start + seconds),
            ]
        }
        try MCEventSynthesis.waitForIdle(of: app, preEvent: true)
        try synthesize(taps, space: .normalized, appFrame: appFrame, name: "tap")
        try MCEventSynthesis.waitForIdle(of: app, preEvent: false)
    }

    /// The press before a slide moves, and the rest before it lifts, so
    /// that the finger lifts without a fling.
    static let slideRestSeconds = 0.1

    /// Presses at the first of points, in the app's points as the tree's
    /// frames are, moves through the others at speed points a second, rests
    /// and lifts, between XCTest's idle waits. appFrame is the app's frame
    /// in the same points.
    func slide(through appPoints: [CGPoint], in appFrame: CGRect, speed: Double) throws {
        let orientation = try MCEventSynthesis.interfaceOrientation(of: app).intValue
        let corners = screenCorners(orientation, appFrame: appFrame)
        let points = appPoints.map { point in
            Self.screenPoint(
                CGPoint(
                    x: (point.x - appFrame.minX) / appFrame.width, y: (point.y - appFrame.minY) / appFrame.height),
                corners: corners)
        }
        var t = Self.slideRestSeconds
        var samples = [MCTouchSample(point: points[0], offset: 0), MCTouchSample(point: points[0], offset: t)]
        for (from, to) in zip(points, points.dropFirst()) {
            t += hypot(to.x - from.x, to.y - from.y) / speed
            samples.append(MCTouchSample(point: to, offset: t))
        }
        samples.append(MCTouchSample(point: points[points.count - 1], offset: t + Self.slideRestSeconds))
        try MCEventSynthesis.waitForIdle(of: app, preEvent: true)
        touched(ProcessInfo.processInfo.systemUptime)
        try MCEventSynthesis.synthesizeTouchPaths(
            [Self.holdingStill(samples)], name: "slide", interfaceOrientation: orientation)
        try MCEventSynthesis.waitForIdle(of: app, preEvent: false)
    }

    func play(_ gesture: Gesture) throws {
        try synthesize(gesture.touches, space: gesture.space, appFrame: app.frame, name: "gesture")
    }

    private func synthesize(_ touches: [[TouchSample]], space: CoordinateSpace, appFrame: CGRect, name: String)
        throws
    {
        let unit =
            space == .normalized
            ? CGSize(width: 1, height: 1) : CGSize(width: 1 / appFrame.width, height: 1 / appFrame.height)
        let orientation = try MCEventSynthesis.interfaceOrientation(of: app).intValue
        let corners = screenCorners(orientation, appFrame: appFrame)
        let paths = touches.map { finger in
            Self.holdingStill(
                finger.map { sample in
                    MCTouchSample(
                        point: Self.screenPoint(
                            CGPoint(x: sample.x * unit.width, y: sample.y * unit.height), corners: corners),
                        offset: sample.t)
                })
        }
        touched(ProcessInfo.processInfo.systemUptime)
        try MCEventSynthesis.synthesizeTouchPaths(paths, name: name, interfaceOrientation: orientation)
    }

    /// point, a fraction of the app's width and height from its top-left, in
    /// screen points as a tap there synthesizes it.
    func screenPoint(_ point: CGPoint, in appFrame: CGRect) throws -> CGPoint {
        let orientation = try MCEventSynthesis.interfaceOrientation(of: app).intValue
        return Self.screenPoint(point, corners: screenCorners(orientation, appFrame: appFrame))
    }

    private static func screenPoint(_ point: CGPoint, corners: (origin: CGPoint, right: CGPoint, down: CGPoint))
        -> CGPoint
    {
        let (origin, right, down) = corners
        return CGPoint(
            x: origin.x + (right.x - origin.x) * point.x + (down.x - origin.x) * point.y,
            y: origin.y + (right.y - origin.y) * point.x + (down.y - origin.y) * point.y)
    }

    /// XCTest drops the time a finger rests without moving, so a finger that
    /// rests before it lifts lifts at its last speed and flings. Moving it a
    /// quarter screen point back and forth at 60 Hz keeps the rest, at 15
    /// points a second.
    static func holdingStill(_ path: [MCTouchSample]) -> [MCTouchSample] {
        let interval = 1.0 / 60
        var output: [MCTouchSample] = []
        for (index, sample) in path.enumerated() {
            if index > 0, path[index - 1].point == sample.point {
                var t = path[index - 1].offset + interval
                var nudge: CGFloat = 0.25
                while t < sample.offset {
                    output.append(
                        MCTouchSample(point: CGPoint(x: sample.point.x + nudge, y: sample.point.y), offset: t))
                    nudge = -nudge
                    t += interval
                }
            }
            output.append(sample)
        }
        return output
    }

    /// The screen points of the app's top-left, top-right and bottom-left
    /// corners. Synthesized events take screen points, which do not turn with
    /// the interface: in landscape the app's x runs along the screen's y. Each
    /// query takes a snapshot of the app, about 0.1 s on a device, so the
    /// synthesizer asks again only when the interface orientation or the
    /// app's frame changes, as a launch on an iPad can change it.
    private func screenCorners(_ orientation: Int, appFrame: CGRect) -> (
        origin: CGPoint, right: CGPoint, down: CGPoint
    ) {
        if let corners, corners.orientation == orientation, corners.appFrame == appFrame {
            return (corners.origin, corners.right, corners.down)
        }
        let screen = { (dx: CGFloat, dy: CGFloat) in
            self.app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).screenPoint
        }
        let found = (origin: screen(0, 0), right: screen(1, 0), down: screen(0, 1))
        corners = (orientation, appFrame, found.origin, found.right, found.down)
        return found
    }
}

extension GestureVelocity {
    var xcui: XCUIGestureVelocity {
        switch self {
        case .slow: .slow
        case .standard: .default
        case .fast: .fast
        case .pointsPerSecond(let speed): XCUIGestureVelocity(rawValue: CGFloat(speed))
        }
    }
}
