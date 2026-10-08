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
    public var maximumElements: Int

    public init(
        recognitionLevel: RecognitionLevel = .accurate,
        recognitionLanguages: [String] = [],
        usesLanguageCorrection: Bool = true,
        minimumTextHeight: Float = 0.006,
        detectsControls: Bool = true,
        detectsIcons: Bool = true,
        maximumElements: Int = 300
    ) {
        self.recognitionLevel = recognitionLevel
        self.recognitionLanguages = recognitionLanguages
        self.usesLanguageCorrection = usesLanguageCorrection
        self.minimumTextHeight = minimumTextHeight
        self.detectsControls = detectsControls
        self.detectsIcons = detectsIcons
        self.maximumElements = maximumElements
    }
}

public enum MobileVisionError: LocalizedError {
    case cannotReadImage(String)
    case noFeaturePrint(String)

    public var errorDescription: String? {
        switch self {
        case .cannotReadImage(let path):
            "cannot read image at \(path)"
        case .noFeaturePrint(let path):
            "could not generate an image feature print for \(path)"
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

    public func find(
        query: String? = nil,
        referenceImageAt referenceURL: URL? = nil,
        in result: MobileVisionResult,
        screenshotAt screenshotURL: URL,
        minimumTextScore: Double = 0.45,
        limit: Int = 10
    ) throws -> MobileVisionFindResult {
        var candidates: [String: ScoredCandidate] = [:]

        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for element in result.elements {
                guard let label = element.label else { continue }
                let score = MobileVisionTextMatcher.score(query: query, candidate: label)
                guard score >= minimumTextScore else { continue }
                candidates[element.id] = ScoredCandidate(
                    score: score,
                    featureDistance: nil,
                    reason: "text",
                    element: element
                )
            }
        }

        if let referenceURL {
            let screenshot = try loadImage(at: screenshotURL)
            let reference = try loadImage(at: referenceURL)
            let referencePrint = try featurePrint(for: reference, path: referenceURL.path)
            var imageCandidates = result.elements.filter {
                $0.kind == .icon || $0.kind == .control
            }
            if imageCandidates.isEmpty {
                imageCandidates = result.elements
            }

            for element in imageCandidates {
                guard let crop = crop(screenshot, to: element.frame) else { continue }
                let print = try featurePrint(for: crop, path: screenshotURL.path)
                var distance: Float = 0
                try print.computeDistance(&distance, to: referencePrint)
                let score = 1 / (1 + Double(distance))
                if let current = candidates[element.id] {
                    candidates[element.id] = ScoredCandidate(
                        score: max(current.score, score),
                        featureDistance: Double(distance),
                        reason: current.reason + "+featurePrint",
                        element: element
                    )
                } else {
                    candidates[element.id] = ScoredCandidate(
                        score: score,
                        featureDistance: Double(distance),
                        reason: "featurePrint",
                        element: element
                    )
                }
            }
        }

        let matches = candidates.values
            .sorted {
                if $0.score == $1.score {
                    return ($0.featureDistance ?? .greatestFiniteMagnitude)
                        < ($1.featureDistance ?? .greatestFiniteMagnitude)
                }
                return $0.score > $1.score
            }
            .prefix(max(0, limit))
            .enumerated()
            .map { index, candidate in
                MobileVisionMatch(
                    rank: index + 1,
                    score: candidate.score,
                    featureDistance: candidate.featureDistance,
                    reason: candidate.reason,
                    element: candidate.element
                )
            }

        return MobileVisionFindResult(
            image: result.image,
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
                sources: raw.sources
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

    private func loadImage(at url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw MobileVisionError.cannotReadImage(url.path)
        }
        return image
    }

    private func crop(_ image: CGImage, to frame: MobileVisionFrame) -> CGImage? {
        let padding = 2.0
        let crop = CGRect(
            x: max(0, frame.x - padding),
            y: max(0, frame.y - padding),
            width: min(Double(image.width) - max(0, frame.x - padding), frame.width + padding * 2),
            height: min(
                Double(image.height) - max(0, frame.y - padding),
                frame.height + padding * 2
            )
        ).integral
        guard crop.width >= 4, crop.height >= 4 else { return nil }
        return image.cropping(to: crop)
    }

    private func featurePrint(
        for image: CGImage,
        path: String
    ) throws -> VNFeaturePrintObservation {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFit
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let result = request.results?.first as? VNFeaturePrintObservation else {
            throw MobileVisionError.noFeaturePrint(path)
        }
        return result
    }
}

private struct RawElement {
    let kind: MobileVisionElementKind
    let label: String?
    let confidence: Double
    let frame: MobileVisionFrame
    let sources: [String]
}

private struct ScoredCandidate {
    let score: Double
    let featureDistance: Double?
    let reason: String
    let element: MobileVisionElement
}
