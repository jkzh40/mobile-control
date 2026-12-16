import CoreGraphics
import Foundation
import MobileControlKit

/// Compares what two screenshots of one screen show around a point, at
/// whatever size each was saved.
public enum PatchComparator {
    /// A patch's side, as a fraction of the screenshot's short edge.
    public static let side = 0.08
    /// The samples across a patch's side. Both patches are drawn at this
    /// size, so a screenshot scaled down for a model compares with a full
    /// one. Fewer samples than 24 halve the noise of a 1024 px JPEG against
    /// its PNG, and keep what a scroll changes.
    static let samples = 12

    /// Whether the two images have one shape, so that a normalized point
    /// names the same place on both.
    public static func sameShape(_ first: CGImage, _ second: CGImage) -> Bool {
        let first = Double(first.width) / Double(first.height)
        let second = Double(second.width) / Double(second.height)
        return abs(first - second) <= 0.01 * max(first, second)
    }

    /// The mean absolute grey difference, from 0 to 255, between the images
    /// in the square around point, which runs from 0 to 1 across each.
    public static func difference(_ first: CGImage, _ second: CGImage, around point: Point) -> Double {
        let first = patch(first, around: point)
        let second = patch(second, around: point)
        let total = zip(first.values, second.values).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
        return Double(total / Float(first.values.count) * 255)
    }

    private static func patch(_ image: CGImage, around point: Point) -> Plane {
        let width = Double(image.width)
        let height = Double(image.height)
        let side = max(1, side * min(width, height))
        let square = CGRect(x: point.x * width - side / 2, y: point.y * height - side / 2, width: side, height: side)
        let rect = square.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !rect.isEmpty, let crop = image.cropping(to: rect) else {
            return Plane(width: samples, height: samples)
        }
        return Pixels(crop, width: samples, height: samples).luminance
    }
}
