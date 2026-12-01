import CoreGraphics
import Foundation
import ImageIO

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
