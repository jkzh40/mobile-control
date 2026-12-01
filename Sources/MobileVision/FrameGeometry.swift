import MobileControlKit

extension Frame {
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var area: Double { max(0, width) * max(0, height) }

    func intersectionArea(with other: Frame) -> Double {
        let intersectionWidth = max(0, min(maxX, other.maxX) - max(x, other.x))
        let intersectionHeight = max(0, min(maxY, other.maxY) - max(y, other.y))
        return intersectionWidth * intersectionHeight
    }

    func intersectionOverArea(of other: Frame) -> Double {
        guard other.area > 0 else { return 0 }
        return intersectionArea(with: other) / other.area
    }

    func intersectionOverUnion(with other: Frame) -> Double {
        let intersection = intersectionArea(with: other)
        let union = area + other.area - intersection
        return union > 0 ? intersection / union : 0
    }

    func normalized(imageWidth: Int, imageHeight: Int) -> Frame {
        Frame(
            x: x / Double(imageWidth), y: y / Double(imageHeight), width: width / Double(imageWidth),
            height: height / Double(imageHeight))
    }

    /// The frame in pixels, from points and the screenshot's pixels per point.
    public func scaled(by factor: Double) -> Frame {
        Frame(x: x * factor, y: y * factor, width: width * factor, height: height * factor)
    }
}
