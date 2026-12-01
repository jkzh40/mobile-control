import Foundation
import MobileControlKit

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
    public let frame: Frame
    public let center: Point
    public let normalizedFrame: Frame
    public let sources: [String]
    /// A barcode's kind, such as QR or EAN13.
    public let symbology: String?

    public init(
        id: String, kind: MobileVisionElementKind, label: String?, confidence: Double, frame: Frame,
        normalizedFrame: Frame, sources: [String], symbology: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.confidence = confidence
        self.frame = frame
        self.center = Point(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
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

    public init(image: MobileVisionImage, query: String?, referenceImage: String?, matches: [MobileVisionMatch]) {
        self.schemaVersion = 1
        self.image = image
        self.query = query
        self.referenceImage = referenceImage
        self.matches = matches
    }
}
