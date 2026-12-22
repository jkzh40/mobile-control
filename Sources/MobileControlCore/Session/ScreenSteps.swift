import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision

/// The steps that read the screen on the Mac: see, find and compare on a
/// screenshot the runner takes, waitScreen on the session's frames, and the
/// steps on a screen selector. A screenshot is decoded once, for the
/// analysis and the overlay.
struct ScreenSteps {
    let session: SessionRecord
    /// The path of one of the step's files: its name with suffix after it.
    let file: (_ suffix: String) -> URL
    /// Plays a step in the runner: a screenshot, or the action at a match.
    let runner: (Step) throws -> StepResult
    /// An image with the run's secrets hidden. It runs on the thread that
    /// takes a scene.
    let hidingSecrets: @Sendable (Artifact) throws -> Artifact
    var reportsChanges: Bool?
    var reportsPixels: Bool?
    /// Whether assertScreen rewrites a baseline the screen does not match.
    var updatesBaselines = false

    /// The step's output, and the reason it failed when it did.
    func run(_ command: Command) throws -> (output: Output, failure: String?) {
        switch command {
        case .see(let reading, let overlay):
            let (image, path, _) = try capture()
            let result = try MobileVisionAnalyzer(reading).analyze(image, path: path)
            return (.seen(result, overlay: try draw(overlay, image, VisionOverlay.boxes(result))), nil)
        case .find(let search):
            let (result, image, _) = try find(search)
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
        case .assertScreen(let assertion):
            return try assertScreen(assertion)
        case .assertLayout(let assertion):
            return try assertLayout(assertion)
        case .waitScreen(let wait):
            let hidingSecrets = hidingSecrets
            let scene = try ScreenWatcher.wait(
                for: try ScreenExpectation(wait), session: session, request: try FrameRequest(),
                thresholds: ChangeGate.Thresholds(settle: wait.quiet, longest: wait.longest),
                analyzer: MobileVisionAnalyzer(wait.reading), directory: file("-scenes"), timeout: wait.timeout,
                hiding: { jpeg, scale in
                    try hidingSecrets(Artifact(fileExtension: "jpg", data: jpeg, scale: scale)).data ?? jpeg
                })
            return (.scene(scene), nil)
        case .tap(let query), .doubleTap(let query), .press(let query, _):
            guard let target = query.selector.screen else { break }
            let index = query.selector.index ?? 0
            let (result, scale) = try poll(target, until: query.timeout) { $0.count > index }
            guard result.matches.count > index else {
                return (
                    .found(result, overlay: nil), "no match for \(query.selector.description) within \(query.timeout) s"
                )
            }
            let action = try runner(
                Step(
                    Self.action(command, at: result.matches[index], scale: scale), reportsChanges: reportsChanges,
                    reportsPixels: reportsPixels))
            return (.found(result, overlay: nil), action.status == .failed ? action.error ?? "the action failed" : nil)
        case .wait(let query), .waitGone(let query):
            guard let target = query.selector.screen else { break }
            let index = query.selector.index ?? 0
            let appears = if case .wait = command { true } else { false }
            let (result, _) = try poll(target, until: query.timeout) { ($0.count > index) == appears }
            let met = (result.matches.count > index) == appears
            let failure =
                appears
                ? "no match for \(query.selector.description) within \(query.timeout) s"
                : "\(query.selector.description) still shows after \(query.timeout) s"
            return (.found(result, overlay: nil), met ? nil : failure)
        case .exists(let selector):
            guard let target = selector.screen else { break }
            return (.found(try find(target.search).result, overlay: nil), nil)
        default: break
        }
        preconditionFailure("\(command.action) is not a screen step")
    }

    /// The layout checks on a screenshot, and on the tree read after it.
    private func assertLayout(_ assertion: LayoutAssertion) throws -> (output: Output, failure: String?) {
        let (image, path, scale) = try capture()
        let read = try runner(Step(.tree(maxDepth: nil)))
        guard read.status == .ok, case .tree(let tree)? = read.output else {
            throw MobileControlError.message("cannot read the tree: \(read.error ?? "no tree")")
        }
        var reading = assertion.reading
        reading.controls = false
        let text = try MobileVisionAnalyzer(reading).analyze(image, path: path).elements
        var report = LayoutChecks.check(tree, text: text, scale: scale, ignoring: assertion.ignore)
        let boxes = report.findings.flatMap { finding in
            finding.elements.map { element in
                VisionOverlay.Box(
                    frame: element.frame.scaled(by: scale), kind: finding.kind == .truncated ? .text : .control,
                    label: finding.kind.rawValue)
            }
        }
        report.overlay = try draw(assertion.overlay, image, boxes)
        return (.layout(report), report.failure)
    }

    /// The search's result on a new screenshot, the screenshot, and its
    /// pixels per point.
    private func find(_ search: ScreenSearch) throws -> (result: MobileVisionFindResult, image: CGImage, scale: Double)
    {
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
        return (result, image, scale)
    }

    /// Finds target on screenshots until the matches meet done or timeout
    /// passes, and returns the last result. Each pass takes a screenshot and
    /// reads it, about half a second on a device.
    private func poll(_ target: ScreenTarget, until timeout: Double, _ done: ([MobileVisionMatch]) -> Bool) throws
        -> (result: MobileVisionFindResult, scale: Double)
    {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let (result, _, scale) = try find(target.search)
            if done(result.matches) || Date() >= deadline { return (result, scale) }
        }
    }

    /// The runner's command that does command at the centre of match: a tap
    /// in pixels, or a one-finger gesture in points for a double tap or a
    /// press, since a gesture takes no pixels.
    static func action(_ command: Command, at match: MobileVisionMatch, scale: Double) throws -> Command {
        let frame = match.element.frame
        let centre = Point(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        let point = Point(x: centre.x / scale, y: centre.y / scale)
        func tap(at start: Double) -> [TouchSample] {
            [TouchSample(x: point.x, y: point.y, t: start), TouchSample(x: point.x, y: point.y, t: start + 0.05)]
        }
        switch command {
        case .doubleTap: return .gesture(try Gesture(touches: [tap(at: 0), tap(at: 0.15)]))
        case .press(_, let seconds):
            return .gesture(
                try Gesture(touches: [
                    [TouchSample(x: point.x, y: point.y, t: 0), TouchSample(x: point.x, y: point.y, t: seconds)]
                ]))
        default: return .tapAt(centre, space: .pixels)
        }
    }

    /// The screenshot decoded upright, its file and its pixels per point.
    private func capture() throws -> (image: CGImage, path: String, scale: Double) {
        let result = try runner(Step(.screenshot))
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
