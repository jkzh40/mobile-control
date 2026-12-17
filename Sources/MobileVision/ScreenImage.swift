import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import UniformTypeIdentifiers

/// Screen captures, decoded upright. A capture holds the panel's pixels with
/// an EXIF orientation tag when the interface is turned. Every coordinate in
/// screenshot pixels is in the upright image.
public enum ScreenImage {
    public static func upright(at url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw MobileVisionError.cannotReadImage(url.path)
        }
        return try upright(source, name: url.path)
    }

    public static func upright(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw MobileVisionError.cannotReadImage("image data")
        }
        return try upright(source, name: "image data")
    }

    /// image with frames, in its pixels, filled black: secrets, and the
    /// masks of an assertScreen.
    public static func covering(_ image: CGImage, _ frames: [Frame]) throws -> CGImage {
        let width = image.width
        let height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw MobileVisionError.invalid("cannot draw the screenshot to cover its frames") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for rect in pixelRects(frames, width: width, height: height) {
            // The context's origin is at the bottom left, the frames' at the top left.
            context.fill(CGRect(x: rect.minX, y: Double(height) - rect.maxY, width: rect.width, height: rect.height))
        }
        guard let covered = context.makeImage() else {
            throw MobileVisionError.invalid("cannot draw the screenshot to cover its frames")
        }
        return covered
    }

    /// The whole pixels frames cover within an image of width and height.
    static func pixelRects(_ frames: [Frame], width: Int, height: Int) -> [CGRect] {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        return frames.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).integral.intersection(bounds) }
            .filter { !$0.isEmpty }
    }

    public static func encoded(_ image: CGImage, as type: UTType) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw MobileVisionError.invalid("cannot encode the image as \(type.identifier)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw MobileVisionError.invalid("cannot encode the image as \(type.identifier)")
        }
        return output as Data
    }

    /// A tagged image decodes and turns in one pass, through ImageIO's
    /// thumbnail at full size.
    private static func upright(_ source: CGImageSource, name: String) throws -> CGImage {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        }
        guard let image else { throw MobileVisionError.cannotReadImage(name) }
        return image
    }
}
