import Foundation
import MobileControlKit
import XCTest

/// Turns the app's coordinates into touches. XCUICoordinate drives taps and
/// drags. Gestures go through MCEventSynthesis, which takes screen points.
@MainActor
final class TouchSynthesizer {
    private let app: XCUIApplication
    private let screen: ScreenCapture
    private var corners: (orientation: Int, origin: CGPoint, right: CGPoint, down: CGPoint)?

    init(app: XCUIApplication, screen: ScreenCapture) {
        self.app = app
        self.screen = screen
    }

    func coordinate(_ point: MobileControlKit.Point, space: CoordinateSpace) throws -> XCUICoordinate {
        switch space {
        case .points:
            let frame = app.frame
            guard (0...frame.width).contains(point.x), (0...frame.height).contains(point.y) else {
                throw RunnerError("point (\(point.x), \(point.y)) is outside the app's \(frame.width)x\(frame.height)")
            }
            return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y))
        case .normalized:
            guard (0...1).contains(point.x), (0...1).contains(point.y) else {
                throw RunnerError("normalized coordinates run from 0 to 1")
            }
            return app.coordinate(withNormalizedOffset: CGVector(dx: point.x, dy: point.y))
        case .pixels:
            let size = try pixelSize()
            let width = Double(size.width)
            let height = Double(size.height)
            guard (0...width).contains(point.x), (0...height).contains(point.y) else {
                throw RunnerError("pixel (\(point.x), \(point.y)) is outside the \(width)x\(height) screenshot")
            }
            return app.coordinate(withNormalizedOffset: CGVector(dx: point.x / width, dy: point.y / height))
        }
    }

    /// The coordinate at the centre of frame, which is in the tree's screen
    /// points. Nil when the centre is outside appFrame, also in screen points.
    func centre(of frame: MobileControlKit.Frame, in appFrame: MobileControlKit.Frame) -> XCUICoordinate? {
        let centre = MobileControlKit.Point(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        guard frame.width > 0, frame.height > 0, appFrame.contains(centre) else { return nil }
        return app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: centre.x - appFrame.x, dy: centre.y - appFrame.y))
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
        guard let orientation = ScreenOrientation(interfaceOrientation: raw) else {
            throw RunnerError("XCTest reported interface orientation \(raw)")
        }
        return screen.uprightSize(orientation)
    }

    func drag(_ drag: Drag) throws {
        try coordinate(drag.start, space: drag.space).press(
            forDuration: drag.pressSeconds, thenDragTo: try coordinate(drag.end, space: drag.space),
            withVelocity: drag.velocity.xcui, thenHoldForDuration: drag.holdSeconds)
    }

    func play(_ gesture: Gesture) throws {
        let frame = app.frame
        let unit =
            gesture.space == .normalized
            ? CGSize(width: 1, height: 1) : CGSize(width: 1 / frame.width, height: 1 / frame.height)
        let orientation = try MCEventSynthesis.interfaceOrientation(of: app).intValue
        let (origin, right, down) = screenCorners(orientation)
        let paths = gesture.touches.map { finger in
            Self.holdingStill(
                finger.map { sample in
                    let nx = sample.x * unit.width
                    let ny = sample.y * unit.height
                    return MCTouchSample(
                        point: CGPoint(
                            x: origin.x + (right.x - origin.x) * nx + (down.x - origin.x) * ny,
                            y: origin.y + (right.y - origin.y) * nx + (down.y - origin.y) * ny),
                        offset: sample.t)
                })
        }
        try MCEventSynthesis.synthesizeTouchPaths(paths, name: "gesture", interfaceOrientation: orientation)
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
    /// synthesizer asks again only when the interface orientation changes.
    private func screenCorners(_ orientation: Int) -> (CGPoint, CGPoint, CGPoint) {
        if let corners, corners.orientation == orientation { return (corners.origin, corners.right, corners.down) }
        let screen = { (dx: CGFloat, dy: CGFloat) in
            self.app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).screenPoint
        }
        let found = (origin: screen(0, 0), right: screen(1, 0), down: screen(0, 1))
        corners = (orientation, found.origin, found.right, found.down)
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
