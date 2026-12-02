import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers

/// Hides secret values in a screenshot: it fills the frame of each element
/// whose text holds one. Text that no element holds, such as text drawn in a
/// game or a web canvas, stays.
enum SecretMask {
    /// The frames, in points, of the elements in tree whose identifier,
    /// label, title, value or placeholder holds one of values.
    static func frames(in tree: ElementNode, holding values: [String]) -> [Frame] {
        let texts = [tree.identifier, tree.label, tree.title, tree.value, tree.placeholder].compactMap { $0 }
        let holds = texts.contains { text in values.contains { text.contains($0) } }
        return (holds ? [tree.frame] : []) + (tree.children ?? []).flatMap { frames(in: $0, holding: values) }
    }

    /// The screenshot, decoded upright, with frames in points filled black,
    /// encoded upright as type. scale is the screenshot's pixels per point.
    static func image(_ data: Data, covering frames: [Frame], scale: Double, as type: UTType) throws -> Data {
        let image = try ScreenImage.upright(data)
        let width = image.width
        let height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw MobileControlError.message("cannot draw the screenshot to hide the secrets") }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for frame in frames {
            // The context's origin is at the bottom left, the frames' at the top left.
            context.fill(
                CGRect(
                    x: frame.x * scale, y: Double(height) - (frame.y + frame.height) * scale,
                    width: frame.width * scale, height: frame.height * scale
                ).integral.intersection(bounds))
        }
        guard let masked = context.makeImage() else {
            throw MobileControlError.message("cannot draw the screenshot to hide the secrets")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { throw MobileControlError.message("cannot encode the screenshot with the secrets hidden") }
        CGImageDestinationAddImage(destination, masked, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw MobileControlError.message("cannot encode the screenshot with the secrets hidden")
        }
        return output as Data
    }
}
