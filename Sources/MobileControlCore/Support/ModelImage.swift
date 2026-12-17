import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers

/// A screenshot made small for a model or a reader: cropped to a region,
/// scaled so its long edge fits, and encoded as JPEG or PNG. The full PNG
/// stays in the artifacts.
public enum ModelImage {
    public static let defaultLongEdge = 1024
    static let quality = 0.8

    public static func jpeg(png: Data, crop: Frame? = nil, scale: Double = 1, longEdge: Int = defaultLongEdge)
        throws -> Data
    {
        try encode(png: png, crop: crop, scale: scale, longEdge: longEdge, as: .jpeg).data
    }

    public struct Encoded: Sendable {
        public var data: Data
        public var mapping: ImageMapping
    }

    /// crop is in points, which scale turns into the upright PNG's pixels. A long
    /// edge of 0 keeps the size.
    public static func encode(png: Data, crop: Frame?, scale: Double, longEdge: Int, as type: UTType) throws
        -> Encoded
    {
        if crop == nil, longEdge > 0, let small = try thumbnail(png, longEdge: longEdge) {
            return Encoded(
                data: try encode(small.image, as: type),
                mapping: ImageMapping(
                    small.image, shows: CGRect(origin: .zero, size: small.screen), of: small.screen, scale: scale))
        }
        var image = try ScreenImage.upright(png)
        let screen = CGSize(width: image.width, height: image.height)
        var shown = CGRect(origin: .zero, size: screen)
        if let crop {
            shown = CGRect(
                x: crop.x * scale, y: crop.y * scale, width: crop.width * scale, height: crop.height * scale
            ).integral.intersection(shown)
            guard !shown.isEmpty, let cropped = image.cropping(to: shown) else {
                throw MobileControlError.message("the crop region is outside the screenshot")
            }
            image = cropped
        }
        let longest = max(image.width, image.height)
        if longEdge > 0, longest > longEdge {
            let ratio = Double(longEdge) / Double(longest)
            let width = max(1, Int((Double(image.width) * ratio).rounded()))
            let height = max(1, Int((Double(image.height) * ratio).rounded()))
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw MobileControlError.message("cannot scale the screenshot") }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else {
                throw MobileControlError.message("cannot scale the screenshot")
            }
            image = scaled
        }
        return Encoded(
            data: try encode(image, as: type), mapping: ImageMapping(image, shows: shown, of: screen, scale: scale))
    }

    /// The image decoded upright at longEdge pixels on its long edge, in one
    /// pass, with the upright screen's size in pixels. Nil when the image is no
    /// larger than longEdge.
    private static func thumbnail(_ png: Data, longEdge: Int) throws -> (image: CGImage, screen: CGSize)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw MobileControlError.message("cannot read the screenshot") }
        guard max(width, height) > longEdge else { return nil }
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: longEdge,
                ] as CFDictionary)
        else { throw MobileControlError.message("cannot scale the screenshot") }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let turned = (5...8).contains(orientation)
        return (image, turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }

    private static func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw MobileControlError.message("cannot encode \(type.preferredFilenameExtension ?? type.identifier)")
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MobileControlError.message("cannot encode \(type.preferredFilenameExtension ?? type.identifier)")
        }
        return output as Data
    }
}

/// How an image's pixels map to the screen's points: the pixel (px, py) is at
/// the point (origin.x + px × pointsPerPixel, origin.y + py × pointsPerPixel).
public struct ImageMapping: Codable, Sendable, Equatable {
    public struct Size: Codable, Sendable, Equatable {
        public var width: Double
        public var height: Double
    }

    /// The image's size in pixels.
    public var width: Int
    public var height: Int
    /// The whole screen's size in points.
    public var screen: Size
    /// The point at the image's top-left pixel.
    public var origin: Point
    public var pointsPerPixel: Double
}

extension ImageMapping {
    /// shown is the region of the upright screen, screen pixels in size, that
    /// image holds. The scale comes from the long edges: the scaler rounds each
    /// side to whole pixels, and the short side's rounding skews its ratio.
    init(_ image: CGImage, shows shown: CGRect, of screen: CGSize, scale: Double) {
        func points(_ pixels: Double) -> Double { (pixels / scale * 100).rounded() / 100 }
        width = image.width
        height = image.height
        self.screen = Size(width: points(screen.width), height: points(screen.height))
        origin = Point(x: points(shown.minX), y: points(shown.minY))
        let longEdge = Double(max(image.width, image.height))
        pointsPerPixel = (max(shown.width, shown.height) / scale / longEdge * 10_000).rounded() / 10_000
    }
}
