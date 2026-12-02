import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers
import XCTest

@testable import MobileControlCore

final class SecretMaskTests: XCTestCase {
    /// Fails when the mask misses the element that holds the secret, fills
    /// one that does not, or places the frame without the scale or the
    /// screenshot's orientation.
    func testTheElementThatHoldsASecretIsFilledInTheUprightScreenshot() throws {
        // The panel is 60 by 40 pixels, tagged to turn upright as 40 by 60.
        let panel = try whitePNG(width: 60, height: 40)
        let tagged = try OrientationTag.png(panel, orientation: ScreenOrientation.landscapeLeft.exifOrientation)
        let field = node("textField", value: "ada, x42y", frame: Frame(x: 5, y: 10, width: 10, height: 5))
        let other = node("staticText", value: "Password", frame: Frame(x: 5, y: 20, width: 10, height: 5))
        let tree = ElementNode(
            type: "application", identifier: "", label: "App", title: "", value: nil, placeholder: nil,
            enabled: true, selected: false, frame: Frame(x: 0, y: 0, width: 20, height: 30),
            children: [field, other])

        let frames = SecretMask.frames(in: tree, holding: ["x42y"])
        let masked = try ScreenImage.upright(try SecretMask.image(tagged, covering: frames, scale: 2, as: .png))

        XCTAssertEqual(frames, [field.frame])
        XCTAssertEqual([masked.width, masked.height], [40, 60])
        XCTAssertEqual(grey(masked, x: 20, y: 25), 0)
        XCTAssertEqual(grey(masked, x: 20, y: 45), 255)
        XCTAssertEqual(grey(masked, x: 2, y: 2), 255)
    }

    private func node(_ type: String, value: String, frame: Frame) -> ElementNode {
        ElementNode(
            type: type, identifier: "", label: "", title: "", value: value, placeholder: nil, enabled: true,
            selected: false, frame: frame, children: nil)
    }

    private func whitePNG(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The red channel at a pixel, counting y from the top.
    private func grey(_ image: CGImage, x: Int, y: Int) -> Int {
        var rgba = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return Int(rgba[0])
    }
}
