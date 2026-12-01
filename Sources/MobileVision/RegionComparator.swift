import CoreGraphics
import Foundation
import MobileControlKit
@preconcurrency import Vision

/// Compares a known region of the screen with a reference: the reference is
/// scaled to fill the region, and only its opaque pixels count.
public enum RegionComparator {
    public static func compare(_ reference: CGImage, in screen: CGImage, region: Frame) throws
        -> RegionComparison
    {
        let rect = CGRect(x: region.x, y: region.y, width: region.width, height: region.height).integral
            .intersection(CGRect(x: 0, y: 0, width: screen.width, height: screen.height))
        guard rect.width >= 4, rect.height >= 4, let crop = screen.cropping(to: rect) else {
            throw MobileVisionError.invalid("the region is outside the screen")
        }
        let width = Int(rect.width)
        let height = Int(rect.height)
        let screenPixels = Pixels(crop, width: width, height: height)
        let referencePixels = Pixels(reference, width: width, height: height)
        let mask = referencePixels.mask
        guard mask.sum >= 16 else { throw MobileVisionError.invalid("the reference has fewer than 16 opaque pixels") }
        try referencePixels.checkDetail(mask: mask)
        let screenGray = screenPixels.luminance
        let referenceGray = referencePixels.luminance
        let gray = MaskedTemplate(referenceGray, mask: mask).correlation(
            with: screenGray, squared: screenGray.squared, at: (0, 0))
        let screenEdges = screenGray.edges
        let edge = MaskedTemplate(referenceGray.edges, mask: mask).correlation(
            with: screenEdges, squared: screenEdges.squared, at: (0, 0))
        var difference: Float = 0
        for index in mask.values.indices where mask.values[index] > 0 {
            difference +=
                abs(screenPixels.red.values[index] - referencePixels.red.values[index])
                + abs(screenPixels.green.values[index] - referencePixels.green.values[index])
                + abs(screenPixels.blue.values[index] - referencePixels.blue.values[index])
        }
        let distance = try featurePrint(crop).distance(to: featurePrint(composited(reference, over: crop)))
        return RegionComparison(
            region: Frame(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
            score: Double((abs(gray) + edge) / 2), grayScore: Double(gray), edgeScore: Double(edge),
            colorDifference: Double(difference / (3 * mask.sum)), featurePrintDistance: distance)
    }

    /// The reference drawn over the region, so its transparent pixels show
    /// what the screen shows there.
    private static func composited(_ reference: CGImage, over background: CGImage) throws -> CGImage {
        guard
            let context = CGContext(
                data: nil, width: background.width, height: background.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw MobileVisionError.invalid("cannot composite the reference") }
        let bounds = CGRect(x: 0, y: 0, width: background.width, height: background.height)
        context.draw(background, in: bounds)
        context.draw(reference, in: bounds)
        guard let image = context.makeImage() else { throw MobileVisionError.invalid("cannot composite the reference") }
        return image
    }

    private static func featurePrint(_ image: CGImage) throws -> VNFeaturePrintObservation {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFit
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let result = request.results?.first else { throw MobileVisionError.noFeaturePrint }
        return result
    }
}

extension VNFeaturePrintObservation {
    fileprivate func distance(to other: VNFeaturePrintObservation) throws -> Double {
        var distance: Float = 0
        try computeDistance(&distance, to: other)
        return Double(distance)
    }
}
