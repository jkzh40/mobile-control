import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import UniformTypeIdentifiers

/// A screenshot made small for a model: cropped to a region, scaled so its
/// long edge fits, and encoded as JPEG. The full PNG stays in the artifacts.
public enum ModelImage {
    public static let defaultLongEdge = 1024
    static let quality = 0.8

    /// crop is in points, which scale turns into the PNG's pixels. A long
    /// edge of 0 keeps the size.
    public static func jpeg(png: Data, crop: Frame? = nil, scale: Double = 1, longEdge: Int = defaultLongEdge)
        throws -> Data
    {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            var image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw MobileControlError.message("cannot read the screenshot") }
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
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw MobileControlError.message("cannot encode JPEG") }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MobileControlError.message("cannot encode JPEG") }
        return output as Data
    }
}
