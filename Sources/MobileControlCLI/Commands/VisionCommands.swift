import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit
import MobileVision

struct VisionOptions: ParsableArguments {
    @Flag(help: "Favour OCR speed over accuracy.")
    var fast = false

    @Option(name: .customLong("language"), help: "OCR language, for example en-US. Repeatable.")
    var languages: [String] = []

    @Option(help: "The smallest text to read, as a fraction of the screenshot's height.")
    var minimumTextHeight: Float = 0.006

    @Flag(help: "Skip rectangle-based control candidates.")
    var noControls = false

    @Flag(help: "Add contour-based icon candidates, which take seconds more.")
    var icons = false

    @Flag(help: "Add QR codes and barcodes, with their payloads as labels, which take 0.4 s more.")
    var barcodes = false

    @Flag(help: "Add regions that stand out as objects, from Vision's objectness saliency.")
    var objects = false

    @Option(help: "Write the screenshot with a box over each element to this PNG.")
    var overlay: String?

    func validate() throws {
        guard (0...1).contains(minimumTextHeight) else {
            throw ValidationError("--minimum-text-height runs from 0 to 1")
        }
    }

    var analyzer: MobileVisionAnalyzer {
        MobileVisionAnalyzer(
            configuration: MobileVisionConfiguration(
                recognitionLevel: fast ? .fast : .accurate, recognitionLanguages: languages,
                minimumTextHeight: minimumTextHeight, detectsControls: !noControls, detectsIcons: icons,
                detectsBarcodes: barcodes, detectsObjects: objects))
    }

    func writeOverlay(_ screen: URL, _ boxes: [VisionOverlay.Box]) throws {
        guard let overlay else { return }
        try VisionOverlay.png(try ScreenImage.upright(at: screen), boxes: boxes).write(to: absolute(overlay))
    }
}

/// A region of the screenshot, in points or pixels.
struct RegionOptions: ParsableArguments {
    @Option(parsing: .upToNextOption, help: "x y width height.")
    var region: [Double] = []

    @Option(name: .customLong("region-space"), help: "points or pixels: what --region is in.")
    var space: CoordinateSpace = .points

    func validate() throws {
        guard region.isEmpty || region.count == 4 else { throw ValidationError("--region takes x y width height") }
        guard space != .normalized || region.isEmpty else {
            throw ValidationError("--region-space is points or pixels")
        }
    }

    /// The region in screenshot pixels, given the screenshot's pixels per point.
    func pixels(scale: Double) -> MobileVisionFrame? {
        guard region.count == 4 else { return nil }
        let factor = space == .pixels ? 1 : scale
        return MobileVisionFrame(
            x: region[0] * factor, y: region[1] * factor, width: region[2] * factor, height: region[3] * factor)
    }
}

/// Takes a screenshot and returns its file and its pixels per point.
private func capture(_ target: TargetOptions, _ execution: ExecutionOptions) throws -> (file: URL, scale: Double) {
    let report = try execution.execute(target.steps(.screenshot))
    guard let screen = report.lastFile, case .artifact(let artifact)? = report.results.last?.output else {
        try printJSON(report)
        throw ExitCode.failure
    }
    return (screen, artifact.scale ?? 1)
}

struct SeeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "see", abstract: "Read the screen with Apple Vision: text, controls and icons, with frames.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var vision: VisionOptions

    func run() throws {
        let screen = try capture(target, execution).file
        let result = try vision.analyzer.analyze(imageAt: screen)
        try vision.writeOverlay(screen, VisionOverlay.boxes(result))
        try printJSON(result)
    }
}

struct FindCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "find", abstract: "Find text or a reference image on the screen.")

    @OptionGroup var target: TargetOptions

    @Option(help: "Text to find.")
    var text: String?

    @Option(help: "A reference icon or image to find.")
    var reference: String?

    @Option(help: "The most matches to return.")
    var limit = 10

    @Option(help: "The lowest fuzzy text score to return, from 0 to 1.")
    var minimumScore = 0.45

    @Option(help: "The lowest template score to return, from 0 to 1.")
    var minimumTemplateScore = 0.8

    @Option(help: "The reference's smallest size on the screen, times its own.")
    var scaleMin = 0.75

    @Option(help: "The reference's largest size on the screen, times its own.")
    var scaleMax = 1.5

    @OptionGroup var region: RegionOptions
    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var vision: VisionOptions

    func validate() throws {
        guard text?.isEmpty == false || reference?.isEmpty == false else {
            throw ValidationError("find needs --text, --reference or both")
        }
        guard limit > 0 else { throw ValidationError("--limit must be above 0") }
        guard (0...1).contains(minimumScore), (0...1).contains(minimumTemplateScore) else {
            throw ValidationError("scores run from 0 to 1")
        }
        guard scaleMin > 0, scaleMax >= scaleMin else {
            throw ValidationError("--scale-min must be above 0 and up to --scale-max")
        }
    }

    func run() throws {
        let (screen, scale) = try capture(target, execution)
        let result = try vision.analyzer.find(
            query: text, referenceImageAt: reference.map(absolute), screenshotAt: screen,
            minimumTextScore: minimumScore,
            templates: TemplateMatchConfiguration(
                minimumScale: scaleMin, maximumScale: scaleMax, minimumScore: minimumTemplateScore, limit: limit,
                region: region.pixels(scale: scale)),
            limit: limit)
        try vision.writeOverlay(screen, VisionOverlay.boxes(result))
        try printJSON(result)
    }
}

struct CompareCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compare", abstract: "Compare a region of the screen with a reference image.",
        discussion: """
            The reference is scaled to fill the region, and only its opaque pixels count. Exits 1 when the score \
            is below --minimum-score, so a script can assert what a region shows.
            """)

    @OptionGroup var target: TargetOptions

    @Option(help: "The reference image.")
    var reference: String

    @Option(help: "The lowest score that passes, from 0 to 1.")
    var minimumScore = 0.8

    @OptionGroup var region: RegionOptions
    @OptionGroup var execution: ExecutionOptions

    @Option(help: "Write the screenshot with the region boxed to this PNG.")
    var overlay: String?

    func validate() throws {
        guard region.region.count == 4 else { throw ValidationError("compare needs --region x y width height") }
        guard (0...1).contains(minimumScore) else { throw ValidationError("--minimum-score runs from 0 to 1") }
    }

    func run() throws {
        let (screen, scale) = try capture(target, execution)
        let upright = try ScreenImage.upright(at: screen)
        guard let pixels = region.pixels(scale: scale) else { throw ValidationError("compare needs --region") }
        let comparison = try RegionComparator.compare(
            try ScreenImage.upright(at: absolute(reference)), in: upright, region: pixels)
        if let overlay {
            try VisionOverlay.png(
                upright,
                boxes: [
                    VisionOverlay.Box(
                        frame: comparison.region, kind: .reference, label: String(format: "%.2f", comparison.score))
                ]
            ).write(to: absolute(overlay))
        }
        try printJSON(comparison)
        if comparison.score < minimumScore { throw ExitCode.failure }
    }
}

/// When a watched screen counts as changed and settled.
struct ChangeOptions: ParsableArguments {
    @Option(help: "Seconds without a change before the screen counts as settled.")
    var quiet = 0.3

    @Option(help: "Seconds of change after which the newest frame is taken anyway.")
    var longest = 2.0

    func validate() throws {
        guard quiet > 0, longest >= quiet else { throw ValidationError("--quiet must be above 0 and up to --longest") }
    }

    var thresholds: ChangeGate.Thresholds { ChangeGate.Thresholds(settle: quiet, longest: longest) }
}

struct WatchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "watch", abstract: "Print a JSON line per scene: each time the screen changes and settles.",
        discussion: """
            Each scene is the newest frame once the screen holds still for --quiet, written as a JPEG and read \
            with Apple Vision. A still screen costs nothing, and frames that arrive while a scene is read are \
            coalesced.
            """)

    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags
    @OptionGroup var frames: FrameOptions
    @OptionGroup var change: ChangeOptions
    @OptionGroup var vision: VisionOptions

    @Option(help: "Scenes to print before stopping.")
    var scenes: Int?

    @Option(help: "Seconds to watch.")
    var seconds = 30.0

    @Flag(help: "Only detect scenes; do not read them.")
    var noAnalysis = false

    @Option(help: "The directory for the scenes' JPEGs. Defaults to a new one in the session's.")
    var output: String?

    func validate() throws {
        guard seconds > 0 else { throw ValidationError("--seconds must be above 0") }
        if let scenes, scenes < 1 { throw ValidationError("--scenes must be 1 or more") }
    }

    func run() throws {
        let request = try frames.request()
        let analyzer = noAnalysis ? nil : vision.analyzer
        let limit = scenes
        try destination.automation().withSession(options: session.options()) { record in
            let directory = output.map(absolute) ?? record.newRunDirectory()
            let printed = Locked(0)
            let done = DispatchSemaphore(value: 0)
            let watcher = try ScreenWatcher(
                session: record, request: request, thresholds: change.thresholds, analyzer: analyzer,
                directory: directory
            ) { scene in
                guard let line = try? JSONEncoder.compact.encode(scene) else { return }
                FileHandle.standardOutput.write(line + Data("\n".utf8))
                if printed.modify({ count in
                    count += 1
                    return count
                }) == limit {
                    done.signal()
                }
            }
            let deadline = Date().addingTimeInterval(seconds)
            while done.wait(timeout: .now() + 0.1) == .timedOut, Date() < deadline, !watcher.ended {}
            watcher.stop()
            if let failure = watcher.failure { throw MobileControlError.message(failure) }
        }
    }
}

struct WaitScreenCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait-screen",
        abstract: "Wait until the screen's pixels settle, or until Apple Vision reads text on it, or no longer does.",
        discussion: """
            The pixel counterpart of wait-stable and wait, for screens the accessibility tree does not describe. \
            Prints the scene that ended the wait, and exits 1 at --timeout.
            """)

    @OptionGroup var destination: DestinationOptions
    @OptionGroup var session: SessionFlags
    @OptionGroup var frames: FrameOptions
    @OptionGroup var change: ChangeOptions
    @OptionGroup var vision: VisionOptions

    @Option(help: "Text to wait for, matched loosely.")
    var text: String?

    @Flag(help: "Wait until --text is no longer on the screen.")
    var gone = false

    @Option(help: "The lowest fuzzy text score that counts as a match, from 0 to 1.")
    var minimumScore = 0.8

    @Option(help: "Seconds to wait before failing.")
    var timeout = 10.0

    func validate() throws {
        if gone, text == nil { throw ValidationError("--gone needs --text") }
        guard timeout > 0 else { throw ValidationError("--timeout must be above 0") }
    }

    func run() throws {
        let request = try frames.request()
        let query = text
        let threshold = minimumScore
        let waitsGone = gone
        let scene = try destination.automation().withSession(options: session.options()) { record in
            try ScreenWatcher.wait(
                session: record, request: request, thresholds: change.thresholds,
                analyzer: query == nil ? nil : vision.analyzer, directory: record.newRunDirectory(), timeout: timeout
            ) { scene in
                guard let query else { return scene.provenance.settled }
                let shows =
                    scene.analysis?.elements.contains {
                        MobileVisionTextMatcher.score(query: query, candidate: $0.label ?? "") >= threshold
                    } ?? false
                return shows != waitsGone
            }
        }
        guard let scene else {
            throw MobileControlError.message(
                "the screen did not \(text.map { gone ? "lose \($0)" : "show \($0)" } ?? "settle") within \(timeout) s")
        }
        try printJSON(scene)
    }
}
