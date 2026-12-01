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
        try encode(png: png, crop: crop, scale: scale, longEdge: longEdge, as: .jpeg)
    }

    /// crop is in points, which scale turns into the upright PNG's pixels. A long
    /// edge of 0 keeps the size.
    public static func encode(png: Data, crop: Frame?, scale: Double, longEdge: Int, as type: UTType) throws -> Data {
        if crop == nil, longEdge > 0, let small = try thumbnail(png, longEdge: longEdge) {
            return try encode(small, as: type)
        }
        var image = try ScreenImage.upright(png)
        if let crop {
            let pixels = CGRect(
                x: crop.x * scale, y: crop.y * scale, width: crop.width * scale, height: crop.height * scale
            ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard !pixels.isEmpty, let cropped = image.cropping(to: pixels) else {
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
        return try encode(image, as: type)
    }

    /// The image decoded upright at longEdge pixels on its long edge, in one
    /// pass. Nil when the image is no larger than longEdge.
    private static func thumbnail(_ png: Data, longEdge: Int) throws -> CGImage? {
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
        return image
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
