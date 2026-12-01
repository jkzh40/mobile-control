import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import Vision

public struct MobileVisionConfiguration: Sendable {
    public enum RecognitionLevel: Sendable {
        case fast
        case accurate
    }

    public var recognitionLevel: RecognitionLevel
    public var recognitionLanguages: [String]
    public var usesLanguageCorrection: Bool
    public var minimumTextHeight: Float
    public var detectsControls: Bool
    public var detectsIcons: Bool
    /// QR codes and barcodes, with their payloads as labels. About 0.4 s on
    /// an 11-inch iPad Pro's screen.
    public var detectsBarcodes: Bool
    /// Regions that stand out as objects, from Vision's objectness saliency.
    public var detectsObjects: Bool
    public var maximumElements: Int

    public init(
        recognitionLevel: RecognitionLevel = .accurate,
        recognitionLanguages: [String] = [],
        usesLanguageCorrection: Bool = true,
        minimumTextHeight: Float = 0.006,
        detectsControls: Bool = true,
        detectsIcons: Bool = true,
        detectsBarcodes: Bool = false,
        detectsObjects: Bool = false,
        maximumElements: Int = 300
    ) {
        self.recognitionLevel = recognitionLevel
        self.recognitionLanguages = recognitionLanguages
        self.usesLanguageCorrection = usesLanguageCorrection
        self.minimumTextHeight = minimumTextHeight
        self.detectsControls = detectsControls
        self.detectsIcons = detectsIcons
        self.detectsBarcodes = detectsBarcodes
        self.detectsObjects = detectsObjects
        self.maximumElements = maximumElements
    }
}

public enum MobileVisionError: LocalizedError {
    case cannotReadImage(String)
    case noFeaturePrint(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .cannotReadImage(let path):
            "cannot read image at \(path)"
        case .noFeaturePrint(let path):
            "could not generate an image feature print for \(path)"
        case .invalid(let message):
            message
        }
    }
}

public struct MobileVisionAnalyzer {
    public let configuration: MobileVisionConfiguration

    public init(configuration: MobileVisionConfiguration = .init()) {
        self.configuration = configuration
    }

    public func analyze(imageAt url: URL) throws -> MobileVisionResult {
        let image = try loadImage(at: url)
        let imageWidth = image.width
        let imageHeight = image.height

        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel =
            configuration.recognitionLevel == .accurate ? .accurate : .fast
        textRequest.usesLanguageCorrection = configuration.usesLanguageCorrection
        textRequest.minimumTextHeight = configuration.minimumTextHeight
        if !configuration.recognitionLanguages.isEmpty {
            textRequest.recognitionLanguages = configuration.recognitionLanguages
        }

        var requests: [VNRequest] = [textRequest]
        let rectangleRequest = VNDetectRectanglesRequest()
        if configuration.detectsControls {
            rectangleRequest.maximumObservations = 128
            rectangleRequest.minimumConfidence = 0.3
            rectangleRequest.minimumSize = 0.01
            rectangleRequest.minimumAspectRatio = 0.05
            rectangleRequest.maximumAspectRatio = 1
            rectangleRequest.quadratureTolerance = 20
            requests.append(rectangleRequest)
        }

        let darkContourRequest = VNDetectContoursRequest()
        let lightContourRequest = VNDetectContoursRequest()
        if configuration.detectsIcons {
            darkContourRequest.maximumImageDimension = 2048
            darkContourRequest.detectsDarkOnLight = true
            lightContourRequest.maximumImageDimension = 2048
            lightContourRequest.detectsDarkOnLight = false
            requests.append(contentsOf: [darkContourRequest, lightContourRequest])
        }

        let barcodeRequest = VNDetectBarcodesRequest()
        if configuration.detectsBarcodes { requests.append(barcodeRequest) }
        let objectRequest = VNGenerateObjectnessBasedSaliencyImageRequest()
        if configuration.detectsObjects { requests.append(objectRequest) }

        try VNImageRequestHandler(cgImage: image).perform(requests)

        let rawText = (textRequest.results ?? []).compactMap { observation -> RawElement? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let label = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return nil }
            return RawElement(
                kind: .text,
                label: label,
                confidence: Double(candidate.confidence),
                frame: pixelFrame(
                    from: observation.boundingBox,
                    imageWidth: imageWidth,
                    imageHeight: imageHeight
                ),
                sources: ["visionText"]
            )
        }

        var rawElements = rawText
        if configuration.detectsControls {
            rawElements.append(
                contentsOf: controlElements(
                    from: rectangleRequest.results ?? [],
                    text: rawText,
                    imageWidth: imageWidth,
                    imageHeight: imageHeight
                )
            )
        }
        if configuration.detectsIcons {
            let observations = [darkContourRequest.results, lightContourRequest.results]
                .compactMap { $0?.first }
            rawElements.append(
                contentsOf: iconElements(
                    from: observations,
                    text: rawText,
                    existing: rawElements,
                    imageWidth: imageWidth,
                    imageHeight: imageHeight
                )
            )
        }

        if configuration.detectsBarcodes {
            rawElements += (barcodeRequest.results ?? []).compactMap { observation in
                guard let payload = observation.payloadStringValue else { return nil }
                return RawElement(
                    kind: .barcode, label: payload, confidence: Double(observation.confidence),
                    frame: pixelFrame(from: observation.boundingBox, imageWidth: imageWidth, imageHeight: imageHeight),
                    sources: ["visionBarcode"],
                    symbology: observation.symbology.rawValue.replacingOccurrences(of: "VNBarcodeSymbology", with: ""))
            }
        }
        if configuration.detectsObjects {
            rawElements += (objectRequest.results?.first?.salientObjects ?? []).map { observation in
                RawElement(
                    kind: .object, label: nil, confidence: Double(observation.confidence),
                    frame: pixelFrame(from: observation.boundingBox, imageWidth: imageWidth, imageHeight: imageHeight),
                    sources: ["visionObjectness"])
            }
        }

        let elements = finalize(
            rawElements,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        return MobileVisionResult(
            image: MobileVisionImage(path: url.path, width: imageWidth, height: imageHeight),
            elements: elements
        )
    }

    /// Text by fuzzy match to the analysis's labels, and a reference image by
    /// template matching anywhere on the screenshot. Both rank together. A
    /// search without a query needs no analysis.
    public func find(
        query: String? = nil,
        referenceImageAt referenceURL: URL? = nil,
        in analysis: MobileVisionResult? = nil,
        screenshotAt screenshotURL: URL,
        minimumTextScore: Double = 0.45,
        templates: TemplateMatchConfiguration = .init(),
        limit: Int = 10
    ) throws -> MobileVisionFindResult {
        var candidates: [MobileVisionMatch] = []
        let hasQuery = query.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let result = try analysis ?? (hasQuery ? analyze(imageAt: screenshotURL) : nil)
        var image = result?.image
        if let query, hasQuery, let result {
            for element in result.elements {
                guard let label = element.label else { continue }
                let score = MobileVisionTextMatcher.score(query: query, candidate: label)
                guard score >= minimumTextScore else { continue }
                candidates.append(MobileVisionMatch(rank: 0, score: score, reason: "text", element: element))
            }
        }

        if let referenceURL {
            let screenshot = try loadImage(at: screenshotURL)
            let reference = try loadImage(at: referenceURL)
            let size = MobileVisionImage(path: screenshotURL.path, width: screenshot.width, height: screenshot.height)
            image = image ?? size
            let matches = try TemplateMatcher(configuration: templates).find(reference, in: screenshot)
            for (index, match) in matches.enumerated() {
                let element = MobileVisionElement(
                    id: "reference-\(index + 1)", kind: .reference, label: nil, confidence: match.score,
                    frame: match.frame,
                    normalizedFrame: match.frame.normalized(imageWidth: size.width, imageHeight: size.height),
                    sources: ["template"])
                candidates.append(
                    MobileVisionMatch(
                        rank: 0, score: match.score, reason: "template", element: element, template: match))
            }
        }

        let matches = candidates.sorted { $0.score > $1.score }.prefix(max(0, limit)).enumerated().map {
            index, match in
            MobileVisionMatch(
                rank: index + 1, score: match.score, reason: match.reason, element: match.element,
                template: match.template)
        }
        guard let image else { throw MobileVisionError.invalid("find needs a query or a reference image") }
        return MobileVisionFindResult(
            image: image,
            query: query,
            referenceImage: referenceURL?.path,
            matches: matches
        )
    }

    private func controlElements(
        from observations: [VNRectangleObservation],
        text: [RawElement],
        imageWidth: Int,
        imageHeight: Int
    ) -> [RawElement] {
        let imageArea = Double(imageWidth * imageHeight)
        return observations.compactMap { observation in
            let frame = pixelFrame(
                from: observation.boundingBox,
                imageWidth: imageWidth,
                imageHeight: imageHeight
            )
            guard frame.width >= 24, frame.height >= 16,
                frame.area / imageArea <= 0.3
            else { return nil }

            let containedText = text.filter {
                frame.intersectionOverArea(of: $0.frame) >= 0.6
            }.sorted { $0.frame.x < $1.frame.x }
            let label = containedText.compactMap(\.label).joined(separator: " ")
            return RawElement(
                kind: .control,
                label: label.isEmpty ? nil : label,
                confidence: max(
                    Double(observation.confidence),
                    containedText.map(\.confidence).max() ?? 0
                ),
                frame: frame,
                sources: label.isEmpty
                    ? ["visionRectangle"]
                    : ["visionRectangle", "visionText"]
            )
        }
    }

    private func iconElements(
        from observations: [VNContoursObservation],
        text: [RawElement],
        existing: [RawElement],
        imageWidth: Int,
        imageHeight: Int
    ) -> [RawElement] {
        var frames: [MobileVisionFrame] = []
        for observation in observations {
            for contour in observation.topLevelContours {
                collectContourFrames(
                    contour,
                    into: &frames,
                    imageWidth: imageWidth,
                    imageHeight: imageHeight
                )
            }
        }

        let imageArea = Double(imageWidth * imageHeight)
        var accepted: [RawElement] = []
        for frame in frames.sorted(by: { $0.area > $1.area }) {
            let aspect = frame.width / max(frame.height, 1)
            guard frame.width >= 12, frame.height >= 12,
                frame.width <= Double(imageWidth) * 0.2,
                frame.height <= Double(imageHeight) * 0.12,
                frame.area / imageArea >= 0.00008,
                frame.area / imageArea <= 0.025,
                aspect >= 0.2, aspect <= 5
            else { continue }
            guard !text.contains(where: { $0.frame.intersectionOverArea(of: frame) >= 0.35 }) else {
                continue
            }
            guard
                !existing.contains(where: {
                    $0.kind == .control && $0.frame.intersectionOverUnion(with: frame) >= 0.75
                })
            else { continue }
            guard !accepted.contains(where: { $0.frame.intersectionOverUnion(with: frame) >= 0.65 })
            else { continue }

            accepted.append(
                RawElement(
                    kind: .icon,
                    label: nil,
                    confidence: 0.5,
                    frame: frame,
                    sources: ["visionContour"]
                )
            )
            if accepted.count >= configuration.maximumElements { break }
        }
        return accepted
    }

    private func collectContourFrames(
        _ contour: VNContour,
        into frames: inout [MobileVisionFrame],
        imageWidth: Int,
        imageHeight: Int,
        depth: Int = 0
    ) {
        guard depth <= 3 else { return }
        let box = contour.normalizedPath.boundingBoxOfPath
        if !box.isNull, !box.isEmpty {
            frames.append(
                pixelFrame(from: box, imageWidth: imageWidth, imageHeight: imageHeight)
            )
        }
        for child in contour.childContours {
            collectContourFrames(
                child,
                into: &frames,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                depth: depth + 1
            )
        }
    }

    private func finalize(
        _ raw: [RawElement],
        imageWidth: Int,
        imageHeight: Int
    ) -> [MobileVisionElement] {
        let sorted = raw.sorted {
            if abs($0.frame.y - $1.frame.y) < 2 {
                if abs($0.frame.x - $1.frame.x) < 2 {
                    return $0.kind.rawValue < $1.kind.rawValue
                }
                return $0.frame.x < $1.frame.x
            }
            return $0.frame.y < $1.frame.y
        }.prefix(configuration.maximumElements)

        var counts: [MobileVisionElementKind: Int] = [:]
        return sorted.map { raw in
            counts[raw.kind, default: 0] += 1
            return MobileVisionElement(
                id: "\(raw.kind.rawValue)-\(counts[raw.kind]!)",
                kind: raw.kind,
                label: raw.label,
                confidence: raw.confidence,
                frame: raw.frame,
                normalizedFrame: raw.frame.normalized(
                    imageWidth: imageWidth,
                    imageHeight: imageHeight
                ),
                sources: raw.sources,
                symbology: raw.symbology
            )
        }
    }

    private func pixelFrame(
        from normalized: CGRect,
        imageWidth: Int,
        imageHeight: Int
    ) -> MobileVisionFrame {
        MobileVisionFrame(
            x: normalized.minX * Double(imageWidth),
            y: (1 - normalized.maxY) * Double(imageHeight),
            width: normalized.width * Double(imageWidth),
            height: normalized.height * Double(imageHeight)
        )
    }

    private func loadImage(at url: URL) throws -> CGImage { try ScreenImage.upright(at: url) }

}

private struct RawElement {
    let kind: MobileVisionElementKind
    let label: String?
    let confidence: Double
    let frame: MobileVisionFrame
    let sources: [String]
    var symbology: String? = nil
}
