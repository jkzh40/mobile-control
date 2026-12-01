import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision

/// The steps that read the screen on the Mac: see, find and compare on a
/// screenshot the runner takes, and waitScreen on the session's frames. A
/// screenshot is decoded once, for the analysis and the overlay.
struct ScreenSteps {
    let session: SessionRecord
    /// The path of one of the step's files: its name with suffix after it.
    let file: (_ suffix: String) -> URL
    /// Takes a screenshot in the runner.
    let screenshot: () throws -> StepResult

    /// The step's output, and the reason it failed when it did.
    func run(_ command: Command) throws -> (output: Output, failure: String?) {
        switch command {
        case .see(let reading, let overlay):
            let (image, path, _) = try capture()
            let result = try MobileVisionAnalyzer(reading).analyze(image, path: path)
            return (.seen(result, overlay: try draw(overlay, image, VisionOverlay.boxes(result))), nil)
        case .find(let search):
            let (image, path, scale) = try capture()
            let reference = try search.reference.map { ($0, try ScreenImage.upright(at: URL(fileURLWithPath: $0))) }
            let result = try MobileVisionAnalyzer(search.reading).find(
                query: search.text, reference: reference, in: image, path: path,
                minimumTextScore: search.minimumScore,
                templates: TemplateMatchConfiguration(
                    minimumScale: search.scaleMin, maximumScale: search.scaleMax,
                    minimumScore: search.minimumTemplateScore, limit: search.limit,
                    region: search.region.map { Self.pixels($0, search.space, scale: scale, in: image) }),
                limit: search.limit)
            let overlay = try draw(search.overlay, image, VisionOverlay.boxes(result))
            let sought = [search.text, search.reference].compactMap { $0 }.joined(separator: " or ")
            return (.found(result, overlay: overlay), result.matches.isEmpty ? "nothing matches \(sought)" : nil)
        case .compare(let check):
            let (image, _, scale) = try capture()
            let comparison = try RegionComparator.compare(
                try ScreenImage.upright(at: URL(fileURLWithPath: check.reference)), in: image,
                region: Self.pixels(check.region, check.space, scale: scale, in: image))
            let box = VisionOverlay.Box(
                frame: comparison.region, kind: .reference, label: String(format: "%.2f", comparison.score))
            let failure =
                comparison.score < check.minimumScore
                ? String(format: "the region scores %.2f, below %.2f", comparison.score, check.minimumScore) : nil
            return (.compared(comparison, overlay: try draw(check.overlay, image, [box])), failure)
        case .waitScreen(let wait):
            let scene = try ScreenWatcher.wait(
                for: try ScreenExpectation(wait), session: session, request: try FrameRequest(),
                thresholds: ChangeGate.Thresholds(settle: wait.quiet, longest: wait.longest),
                analyzer: MobileVisionAnalyzer(wait.reading), directory: file("-scenes"), timeout: wait.timeout)
            return (.scene(scene), nil)
        default:
            preconditionFailure("\(command.action) is not a screen step")
        }
    }

    /// The screenshot decoded upright, its file and its pixels per point.
    private func capture() throws -> (image: CGImage, path: String, scale: Double) {
        let result = try screenshot()
        guard result.status == .ok, case .artifact(let artifact)? = result.output, let data = artifact.data else {
            throw MobileControlError.message("the screenshot failed: \(result.error ?? "no image")")
        }
        let file = file(".png")
        try data.write(to: file)
        return (try ScreenImage.upright(data), file.path, artifact.scale ?? 1)
    }

    /// Writes the screenshot with boxes over it when asked, and returns its path.
    private func draw(_ overlay: Bool, _ image: CGImage, _ boxes: [VisionOverlay.Box]) throws -> String? {
        guard overlay else { return nil }
        let file = file("-overlay.png")
        try VisionOverlay.png(image, boxes: boxes).write(to: file)
        return file.path
    }

    /// region in the upright screenshot's pixels.
    static func pixels(_ region: Frame, _ space: CoordinateSpace, scale: Double, in image: CGImage) -> Frame {
        switch space {
        case .points: region.scaled(by: scale)
        case .pixels: region
        case .normalized:
            Frame(
                x: region.x * Double(image.width), y: region.y * Double(image.height),
                width: region.width * Double(image.width), height: region.height * Double(image.height))
        }
    }
}

extension MobileVisionAnalyzer {
    public init(_ reading: ScreenReading) {
        self.init(
            configuration: MobileVisionConfiguration(
                recognitionLevel: reading.fast ? .fast : .accurate, recognitionLanguages: reading.languages,
                minimumTextHeight: Float(reading.minimumTextHeight), detectsControls: reading.controls,
                detectsIcons: reading.icons, detectsBarcodes: reading.barcodes, detectsObjects: reading.objects))
    }
}
