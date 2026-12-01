import Foundation
import ImageIO
import MobileControlKit
import UIKit
import XCTest

/// The runner's one way to capture the screen, for screenshot steps and for
/// each frame of a stream. A capture holds the panel's pixels in the panel's
/// layout, and the interface orientation that turns them upright.
struct ScreenCapture: Sendable {
    enum Encoding {
        case png
        case jpeg(quality: Double)
    }

    struct Image {
        let data: Data
        let orientation: ScreenOrientation
        /// Seconds since the device started, when the capture finished.
        let time: TimeInterval
        let seconds: TimeInterval
    }

    /// The panel's size in pixels, as the panel is laid out.
    let panel: CGSize
    /// Pixels per point.
    let scale: Double

    /// Measures the main screen from XCTest: the panel from a capture's
    /// pixels, the scale from those over the home screen's points. The
    /// runner's own UIScreen does not serve: Xcode's runner app declares no
    /// launch screen, so on some iPads it gets a letterboxed legacy screen.
    @MainActor static func measure() throws -> ScreenCapture {
        let capture = try MCScreenCapture(uniformTypeIdentifier: "public.jpeg", quality: 0.1)
        guard let source = CGImageSourceCreateWithData(capture.data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double,
            let height = properties[kCGImagePropertyPixelHeight] as? Double
        else { throw RunnerError("the test daemon's screenshot has no size") }
        let points = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame.size
        guard points.width > 0, points.height > 0 else { throw RunnerError("the home screen has no size") }
        return ScreenCapture(
            panel: CGSize(width: width, height: height),
            scale: max(width, height) / Double(max(points.width, points.height)))
    }

    func capture(_ encoding: Encoding) throws -> Image {
        let started = ProcessInfo.processInfo.systemUptime
        let capture: MCScreenCapture
        switch encoding {
        case .png: capture = try MCScreenCapture(uniformTypeIdentifier: "public.png", quality: 1)
        case .jpeg(let quality):
            capture = try MCScreenCapture(uniformTypeIdentifier: "public.jpeg", quality: quality)
        }
        let finished = ProcessInfo.processInfo.systemUptime
        guard let orientation = ScreenOrientation(interfaceOrientation: capture.interfaceOrientation) else {
            throw RunnerError("XCTest reported interface orientation \(capture.interfaceOrientation)")
        }
        return Image(data: capture.data, orientation: orientation, time: finished, seconds: finished - started)
    }

    /// The screen point under a point of the upright screen, from 0 to 1 on
    /// each axis, inset a point from the edges. Screen points keep the
    /// panel's layout; the turns match the orientation's EXIF tag.
    func screenPoint(upright point: (x: Double, y: Double), orientation: ScreenOrientation) -> CGPoint {
        let (x, y): (Double, Double) =
            switch orientation {
            case .portrait: (point.x, point.y)
            case .portraitUpsideDown: (1 - point.x, 1 - point.y)
            case .landscapeLeft: (point.y, 1 - point.x)
            case .landscapeRight: (1 - point.y, point.x)
            }
        let width = panel.width / scale
        let height = panel.height / scale
        return CGPoint(x: min(max(x * width, 1), width - 1), y: min(max(y * height, 1), height - 1))
    }

    /// The screen's size in pixels as it shows the interface.
    func uprightSize(_ orientation: ScreenOrientation) -> CGSize {
        orientation.isLandscape ? CGSize(width: panel.height, height: panel.width) : panel
    }
}
