import Foundation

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
        self.center = frame.center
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

public struct TemplateMatch: Codable, Equatable, Sendable {
    /// In screenshot pixels.
    public let frame: Frame
    /// The mean of the absolute grey score and the edge score. Luminance alone
    /// also matches a shape of the same brightness, such as a switch's knob
    /// for a white icon; edges confirm the outline.
    public let score: Double
    /// Normalized cross-correlation of luminance. Negative when the screen
    /// shows the reference with its light and dark swapped, as dark mode does.
    public let grayScore: Double
    /// Normalized cross-correlation of edge strength, which tint and dark mode
    /// change less than luminance.
    public let edgeScore: Double
    /// The match's size over the reference's.
    public let scale: Double

    public init(frame: Frame, score: Double, grayScore: Double, edgeScore: Double, scale: Double) {
        self.frame = frame
        self.score = score
        self.grayScore = grayScore
        self.edgeScore = edgeScore
        self.scale = scale
    }
}

/// How well a region of the screen shows a reference image, as evidence
/// rather than one opaque number.
public struct RegionComparison: Codable, Equatable, Sendable {
    public let region: Frame
    /// The mean of the absolute grey and the edge scores, as template matches
    /// score, from 0 to 1.
    public let score: Double
    /// Normalized cross-correlation of luminance over the reference's opaque
    /// pixels. Negative when light and dark are swapped.
    public let grayScore: Double
    public let edgeScore: Double
    /// The mean absolute difference of red, green and blue over the opaque
    /// pixels, from 0 to 1. It tells a recoloured icon from the same shape.
    public let colorDifference: Double
    /// Vision's feature-print distance between the region and the reference
    /// over it: small for images that look alike as a whole.
    public let featurePrintDistance: Double

    public init(
        region: Frame, score: Double, grayScore: Double, edgeScore: Double, colorDifference: Double,
        featurePrintDistance: Double
    ) {
        self.region = region
        self.score = score
        self.grayScore = grayScore
        self.edgeScore = edgeScore
        self.colorDifference = colorDifference
        self.featurePrintDistance = featurePrintDistance
    }
}

public struct ChangeEvidence: Codable, Equatable, Sendable {
    /// Mean absolute grey difference over the screen, from 0 to 255.
    public let mean: Double
    /// The same over the most changed of the 8 by 8 cells.
    public let cell: Double
    public let turned: Bool

    public init(mean: Double, cell: Double, turned: Bool) {
        self.mean = mean
        self.cell = cell
        self.turned = turned
    }
}

/// A watched screen once it changed and settled: the newest frame, and what
/// Apple Vision read on it.
public struct ScreenScene: Codable, Equatable, Sendable {
    /// How the scene came about.
    public struct Provenance: Codable, Equatable, Sendable {
        /// The frame whose change started the scene.
        public let firstSequence: Int
        /// Frames the gate saw between the first change and the scene.
        public let coalesced: Int
        /// Seconds from the first change to the scene.
        public let waitedSeconds: Double
        /// False when the screen went on changing for the longest wait.
        public let settled: Bool
        public let change: ChangeEvidence?
        public let analysisSeconds: Double?

        public init(
            firstSequence: Int, coalesced: Int, waitedSeconds: Double, settled: Bool, change: ChangeEvidence?,
            analysisSeconds: Double?
        ) {
            self.firstSequence = firstSequence
            self.coalesced = coalesced
            self.waitedSeconds = waitedSeconds
            self.settled = settled
            self.change = change
            self.analysisSeconds = analysisSeconds
        }
    }

    public let sequence: Int
    /// Seconds from the start of the watch to the frame's arrival.
    public let time: Double
    public let orientation: ScreenOrientation
    /// The frame, a JPEG tagged with its orientation.
    public let file: String
    public let analysis: MobileVisionResult?
    public let provenance: Provenance
    /// The frames of the whole watch, on the scene that ended a wait.
    public var totals: WatchTotals?

    public init(
        sequence: Int, time: Double, orientation: ScreenOrientation, file: String, analysis: MobileVisionResult?,
        provenance: Provenance
    ) {
        self.sequence = sequence
        self.time = time
        self.orientation = orientation
        self.file = file
        self.analysis = analysis
        self.provenance = provenance
    }
}

/// What a watch of the screen saw as a whole. The runner sends no frame for an
/// identical capture, so a still screen leaves received at 0.
public struct WatchTotals: Codable, Equatable, Sendable, CustomStringConvertible {
    public var received: Int
    /// Frames a newer one replaced before the gate looked, during an analysis.
    public var superseded: Int
    /// Frames the gate found no different from the last scene, so they
    /// started none.
    public var unchanged: Int
    public var scenes: Int
    public var seconds: Double

    public init(received: Int, superseded: Int, unchanged: Int, scenes: Int, seconds: Double) {
        self.received = received
        self.superseded = superseded
        self.unchanged = unchanged
        self.scenes = scenes
        self.seconds = seconds
    }

    public var description: String {
        "\(received) frames received, \(superseded) superseded, \(unchanged) unchanged, \(scenes) scenes in "
            + String(format: "%.1f s", seconds)
    }
}

/// What an assertScreen found. The difference fields are nil when there was
/// no baseline or the sizes differ.
public struct BaselineComparison: Codable, Equatable, Sendable {
    public var baseline: String
    /// The share of the compared pixels that differ, from 0 to 1.
    public var difference: Double?
    public var differingPixels: Int?
    /// The pixels outside the masks.
    public var comparedPixels: Int?
    /// The frames the masks filled, as many as the regions and the elements their selectors matched.
    public var masked: Int
    /// The screen with the masks filled, written when the step fails.
    public var actual: String?
    /// The screen faded with the differing pixels red, written when the step fails on a difference.
    public var diff: String?
    /// True when the step wrote the screen as the baseline: it had none, or the run updates baselines.
    public var wroteBaseline: Bool?

    public init(baseline: String, masked: Int) {
        self.baseline = baseline
        self.masked = masked
    }
}
