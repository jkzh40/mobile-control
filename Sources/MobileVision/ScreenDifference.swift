import CoreGraphics
import Foundation
import MobileControlKit

/// How a screen differs from its baseline, pixel by pixel, outside the
/// masks.
public struct ScreenDifference {
    /// A pixel differs when a channel differs by more than this share of
    /// its range. Below it lie the colour shifts of dithering and of an
    /// antialiased edge.
    public static let pixelThreshold = 0.1

    public let differingPixels: Int
    /// The pixels outside the masks.
    public let comparedPixels: Int
    /// The screen faded, with differing pixels red and masked pixels black.
    public let image: CGImage

    /// The share of the compared pixels that differ. 0 when masks cover the screen.
    public var share: Double { comparedPixels == 0 ? 0 : Double(differingPixels) / Double(comparedPixels) }

    /// Compares two images of the same size. masks are frames in pixels.
    public static func between(_ baseline: CGImage, _ screen: CGImage, masks: [Frame]) throws -> ScreenDifference {
        precondition(baseline.width == screen.width && baseline.height == screen.height, "the sizes differ")
        let width = screen.width
        let height = screen.height
        let before = try rgba(baseline)
        let after = try rgba(screen)
        var masked = [Bool](repeating: false, count: width * height)
        for rect in ScreenImage.pixelRects(masks, width: width, height: height) {
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) { masked[y * width + x] = true }
            }
        }
        let threshold = Int((pixelThreshold * 255).rounded())
        var diff = [UInt8](repeating: 0, count: width * height * 4)
        var differing = 0
        var compared = 0
        for index in 0..<(width * height) {
            let offset = index * 4
            diff[offset + 3] = 255
            if masked[index] { continue }
            compared += 1
            var largest = 0
            for channel in 0..<3 {
                largest = max(largest, abs(Int(before[offset + channel]) - Int(after[offset + channel])))
            }
            if largest > threshold {
                differing += 1
                diff[offset] = 255
                continue
            }
            let luminance =
                (299 * Int(after[offset]) + 587 * Int(after[offset + 1]) + 114 * Int(after[offset + 2])) / 1000
            let faded = UInt8(255 - (255 - luminance) / 4)
            diff[offset] = faded
            diff[offset + 1] = faded
            diff[offset + 2] = faded
        }
        return ScreenDifference(
            differingPixels: differing, comparedPixels: compared, image: try image(diff, width: width, height: height))
    }

    /// The image's pixels as sRGB red, green, blue and alpha bytes, row by row from the top.
    private static func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw MobileVisionError.invalid("cannot read the image's pixels") }
        return bytes
    }

    private static func image(_ bytes: [UInt8], width: Int, height: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw MobileVisionError.invalid("cannot draw the difference image") }
        return image
    }
}
