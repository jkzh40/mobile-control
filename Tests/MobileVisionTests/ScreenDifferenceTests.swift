import CoreGraphics
import Foundation
import MobileControlKit
import XCTest

@testable import MobileVision

final class ScreenDifferenceTests: XCTestCase {
    /// A pixel counts when a channel moves past the threshold, and a masked
    /// pixel never counts nor joins the compared pixels.
    func testPixelsDifferBeyondTheThresholdOutsideTheMasks() throws {
        let baseline = try image(width: 20, height: 10) { _, _ in (200, 200, 200) }
        let screen = try image(width: 20, height: 10) { x, y in
            switch (x, y) {
            case (0..<4, 0..<2): (100, 200, 200)
            case (10..<12, 0..<10): (0, 0, 0)
            case (5, 5): (215, 200, 200)
            default: (200, 200, 200)
            }
        }

        let difference = try ScreenDifference.between(
            baseline, screen, masks: [Frame(x: 10, y: 0, width: 2, height: 10)])

        XCTAssertEqual(difference.differingPixels, 8)
        XCTAssertEqual(difference.comparedPixels, 200 - 20)
        XCTAssertEqual(difference.share, 8.0 / 180, accuracy: 1e-9)
    }

    /// The diff image shows where to look: red where pixels differ, black
    /// under the masks, and the screen faded elsewhere.
    func testTheDiffImageMarksDifferingAndMaskedPixels() throws {
        let baseline = try image(width: 8, height: 8) { _, _ in (0, 0, 0) }
        let screen = try image(width: 8, height: 8) { x, y in x == 1 && y == 6 ? (255, 255, 255) : (0, 0, 0) }

        let diff = try ScreenDifference.between(baseline, screen, masks: [Frame(x: 4, y: 0, width: 4, height: 8)])
            .image

        let pixels = try rgb(diff)
        XCTAssertEqual(pixels(1, 6), [255, 0, 0])
        XCTAssertEqual(pixels(5, 3), [0, 0, 0])
        XCTAssertEqual(pixels(0, 0), [192, 192, 192])
    }

    /// The masks cover the same pixels in the image as in the comparison,
    /// from the top left.
    func testCoveringFillsTheFramesFromTheTopLeft() throws {
        let covered = try ScreenImage.covering(
            try image(width: 10, height: 10) { _, _ in (255, 255, 255) }, [Frame(x: 0, y: 0, width: 5, height: 2)])

        let pixels = try rgb(covered)
        XCTAssertEqual(pixels(4, 1), [0, 0, 0])
        XCTAssertEqual(pixels(4, 2), [255, 255, 255])
        XCTAssertEqual(pixels(5, 0), [255, 255, 255])
    }

    private func image(width: Int, height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                bytes.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 3, with: [r, g, b])
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// The image's red, green and blue at a point from the top left.
    private func rgb(_ image: CGImage) throws -> (Int, Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(
                CGContext(
                    data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let width = image.width
        return { x, y in Array(bytes[(y * width + x) * 4..<(y * width + x) * 4 + 3]) }
    }
}
