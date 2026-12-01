import Foundation

public struct MobileVisionPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct MobileVisionFrame: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var area: Double { max(0, width) * max(0, height) }

    func intersectionArea(with other: MobileVisionFrame) -> Double {
        let intersectionWidth = max(0, min(maxX, other.maxX) - max(x, other.x))
        let intersectionHeight = max(0, min(maxY, other.maxY) - max(y, other.y))
        return intersectionWidth * intersectionHeight
    }

    func intersectionOverArea(of other: MobileVisionFrame) -> Double {
        guard other.area > 0 else { return 0 }
        return intersectionArea(with: other) / other.area
    }

    func intersectionOverUnion(with other: MobileVisionFrame) -> Double {
        let intersection = intersectionArea(with: other)
        let union = area + other.area - intersection
        return union > 0 ? intersection / union : 0
    }

    func normalized(imageWidth: Int, imageHeight: Int) -> MobileVisionFrame {
        MobileVisionFrame(
            x: x / Double(imageWidth),
            y: y / Double(imageHeight),
            width: width / Double(imageWidth),
            height: height / Double(imageHeight)
        )
    }
}

public enum MobileVisionElementKind: String, Codable, Sendable {
    case text
    case control
    case icon
    case barcode
    /// A region that stands out as an object, whatever it is.
    case object
    /// Where a reference image shows.
    case reference
}

public struct MobileVisionElement: Codable, Equatable, Sendable {
    public let id: String
    public let kind: MobileVisionElementKind
    public let label: String?
    public let confidence: Double
    public let frame: MobileVisionFrame
    public let center: MobileVisionPoint
    public let normalizedFrame: MobileVisionFrame
    public let sources: [String]
    /// A barcode's kind, such as QR or EAN13.
    public let symbology: String?

    public init(
        id: String,
        kind: MobileVisionElementKind,
        label: String?,
        confidence: Double,
        frame: MobileVisionFrame,
        normalizedFrame: MobileVisionFrame,
        sources: [String],
        symbology: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.confidence = confidence
        self.frame = frame
        self.center = MobileVisionPoint(
            x: frame.x + frame.width / 2,
            y: frame.y + frame.height / 2
        )
        self.normalizedFrame = normalizedFrame
        self.sources = sources
        self.symbology = symbology
    }
}

public struct MobileVisionImage: Codable, Equatable, Sendable {
    public let path: String
    public let width: Int
    public let height: Int
    public let coordinateOrigin: String

    public init(path: String, width: Int, height: Int) {
        self.path = path
        self.width = width
        self.height = height
        self.coordinateOrigin = "topLeft"
    }
}

public struct MobileVisionSummary: Codable, Equatable, Sendable {
    public let textCount: Int
    public let controlCount: Int
    public let iconCount: Int
    public let barcodeCount: Int
    public let objectCount: Int

    public init(elements: [MobileVisionElement]) {
        textCount = elements.count { $0.kind == .text }
        controlCount = elements.count { $0.kind == .control }
        iconCount = elements.count { $0.kind == .icon }
        barcodeCount = elements.count { $0.kind == .barcode }
        objectCount = elements.count { $0.kind == .object }
    }
}

public struct MobileVisionResult: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let image: MobileVisionImage
    public let summary: MobileVisionSummary
    public let elements: [MobileVisionElement]

    public init(image: MobileVisionImage, elements: [MobileVisionElement]) {
        self.schemaVersion = 1
        self.image = image
        self.summary = MobileVisionSummary(elements: elements)
        self.elements = elements
    }
}

public struct MobileVisionMatch: Codable, Equatable, Sendable {
    public let rank: Int
    public let score: Double
    /// text or template.
    public let reason: String
    public let element: MobileVisionElement
    /// A template match's evidence.
    public let template: TemplateMatch?

    public init(rank: Int, score: Double, reason: String, element: MobileVisionElement, template: TemplateMatch? = nil)
    {
        self.rank = rank
        self.score = score
        self.reason = reason
        self.element = element
        self.template = template
    }
}

public struct MobileVisionFindResult: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let image: MobileVisionImage
    public let query: String?
    public let referenceImage: String?
    public let matches: [MobileVisionMatch]

    public init(
        image: MobileVisionImage,
        query: String?,
        referenceImage: String?,
        matches: [MobileVisionMatch]
    ) {
        self.schemaVersion = 1
        self.image = image
        self.query = query
        self.referenceImage = referenceImage
        self.matches = matches
    }
}
