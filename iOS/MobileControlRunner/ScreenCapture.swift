import Foundation
import MobileControlKit
import UIKit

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

    @MainActor static var main: ScreenCapture {
        ScreenCapture(panel: UIScreen.main.nativeBounds.size, scale: Double(UIScreen.main.nativeScale))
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

    /// The screen's size in pixels as it shows the interface.
    func uprightSize(_ orientation: ScreenOrientation) -> CGSize {
        orientation.isLandscape ? CGSize(width: panel.height, height: panel.width) : panel
    }
}
