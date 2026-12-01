import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit
import MobileVision

/// How Apple Vision reads the screen. An option not given keeps the step's
/// default.
struct VisionOptions: ParsableArguments {
    @Flag(help: "Favour OCR speed over accuracy.")
    var fast = false

    @Option(name: .customLong("language"), help: "OCR language, for example en-US. Repeatable.")
    var languages: [String] = []

    @Option(help: "The smallest text to read, as a fraction of the screenshot's height.")
    var minimumTextHeight: Double?

    @Flag(help: "Skip rectangle-based control candidates.")
    var noControls = false

    @Flag(help: "Add contour-based icon candidates, which take seconds more.")
    var icons = false

    @Flag(help: "Add QR codes and barcodes, with their payloads as labels, which take 0.4 s more.")
    var barcodes = false

    @Flag(help: "Add regions that stand out as objects, from Vision's objectness saliency.")
    var objects = false

    var reading: ScreenReading {
        var reading = ScreenReading()
        if fast { reading.fast = true }
        if !languages.isEmpty { reading.languages = languages }
        if let minimumTextHeight { reading.minimumTextHeight = minimumTextHeight }
        if noControls { reading.controls = false }
        if icons { reading.icons = true }
        if barcodes { reading.barcodes = true }
        if objects { reading.objects = true }
        return reading
    }

    func validate() throws { try checked(reading.validate) }
}

struct RegionOptions: ParsableArguments {
    @Option(parsing: .upToNextOption, help: "x y width height.")
    var region: [Double] = []

    @Option(name: .customLong("region-space"), help: "points, pixels or normalized: what --region is in.")
    var space: CoordinateSpace?

    func validate() throws {
        guard region.isEmpty || region.count == 4 else { throw ValidationError("--region takes x y width height") }
    }

    var frame: Frame? {
        region.count == 4 ? Frame(x: region[0], y: region[1], width: region[2], height: region[3]) : nil
    }
}

/// Turns a step's CommandError into a usage error.
private func checked(_ validate: () throws -> Void) throws {
    do {
        try validate()
    } catch let error as CommandError {
        throw ValidationError(error.message)
    }
}

/// Runs a screen step and prints the report. Copies the step's overlay to
/// overlay when given. Exits 1 when a step failed.
private func runScreenStep(_ steps: [Step], _ execution: ExecutionOptions, overlay: String?) throws {
    let report = try execution.execute(steps)
    if let overlay, let written = report.results.lazy.compactMap(\.output?.overlay).first {
        let destination = absolute(overlay)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: written), to: destination)
    }
    try printJSON(report)
    if !report.succeeded { throw ExitCode.failure }
}

struct SeeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "see", abstract: "Read the screen with Apple Vision: text, controls and icons, with frames.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var vision: VisionOptions

    @Option(help: "Write the screenshot with a box over each element to this PNG.")
    var overlay: String?

    func run() throws {
        try runScreenStep(
            target.steps(.see(vision.reading, overlay: overlay != nil)), execution, overlay: overlay)
    }
}

struct FindCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "find", abstract: "Find text or a reference image on the screen.",
        discussion: "Exits 1 when nothing matches.")

    @OptionGroup var target: TargetOptions

    @Option(help: "Text to find.")
    var text: String?

    @Option(help: "A reference icon or image to find.")
    var reference: String?

    @Option(help: "The most matches to return.")
    var limit: Int?

    @Option(help: "The lowest fuzzy text score to return, from 0 to 1.")
    var minimumScore: Double?

    @Option(help: "The lowest template score to return, from 0 to 1.")
    var minimumTemplateScore: Double?

    @Option(help: "The reference's smallest size on the screen, times its own.")
    var scaleMin: Double?

    @Option(help: "The reference's largest size on the screen, times its own.")
    var scaleMax: Double?

    @OptionGroup var region: RegionOptions
    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var vision: VisionOptions

    @Option(help: "Write the screenshot with a box over each match to this PNG.")
    var overlay: String?

    private var search: ScreenSearch {
        var search = ScreenSearch(text: text, reference: reference.map { absolute($0).path })
        search.region = region.frame
        if let space = region.space { search.space = space }
        if let limit { search.limit = limit }
        if let minimumScore { search.minimumScore = minimumScore }
        if let minimumTemplateScore { search.minimumTemplateScore = minimumTemplateScore }
        if let scaleMin { search.scaleMin = scaleMin }
        if let scaleMax { search.scaleMax = scaleMax }
        search.reading = vision.reading
        search.overlay = overlay != nil
        return search
    }

    func validate() throws { try checked(search.validate) }

    func run() throws { try runScreenStep(target.steps(.find(search)), execution, overlay: overlay) }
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
    var minimumScore: Double?

    @OptionGroup var region: RegionOptions
    @OptionGroup var execution: ExecutionOptions

    @Option(help: "Write the screenshot with the region boxed to this PNG.")
    var overlay: String?

    private func comparison() throws -> ScreenComparison {
        guard let frame = region.frame else { throw ValidationError("compare needs --region x y width height") }
        var comparison = ScreenComparison(reference: absolute(reference).path, region: frame)
        if let space = region.space { comparison.space = space }
        if let minimumScore { comparison.minimumScore = minimumScore }
        comparison.overlay = overlay != nil
        return comparison
    }

    func validate() throws { try checked(try comparison().validate) }

    func run() throws { try runScreenStep(target.steps(.compare(try comparison())), execution, overlay: overlay) }
}

/// When a watched screen counts as changed and settled. An option not given
/// keeps the default.
struct ChangeOptions: ParsableArguments {
    @Option(help: "Seconds without a change before the screen counts as settled.")
    var quiet: Double?

    @Option(help: "Seconds of change after which the newest frame is taken anyway.")
    var longest: Double?

    /// The thresholds of a watch, which is not a step.
    func thresholds() throws -> ChangeGate.Thresholds {
        var thresholds = ChangeGate.Thresholds()
        if let quiet { thresholds.settle = quiet }
        if let longest { thresholds.longest = longest }
        guard thresholds.settle > 0, thresholds.longest >= thresholds.settle else {
            throw ValidationError("--quiet must be above 0 and up to --longest")
        }
        return thresholds
    }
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
        _ = try change.thresholds()
    }

    func run() throws {
        let request = try frames.request()
        let analyzer = noAnalysis ? nil : MobileVisionAnalyzer(vision.reading)
        let limit = scenes
        try destination.automation().withSession(options: session.options()) { record in
            let directory = output.map(absolute) ?? record.newRunDirectory()
            let printed = Locked(0)
            let done = DispatchSemaphore(value: 0)
            let watcher = try ScreenWatcher(
                session: record, request: request, thresholds: try change.thresholds(), analyzer: analyzer,
                directory: directory
            ) { scene in
                FileHandle.standardOutput.write(try JSONEncoder.compact.encode(scene) + Data("\n".utf8))
                if printed.modify({ count in
                    count += 1
                    return count
                }) == limit {
                    done.signal()
                }
            }
            watcher.run(until: done, timeout: seconds)
            FileHandle.standardOutput.write(
                try JSONEncoder.compact.encode(["totals": watcher.totals]) + Data("\n".utf8))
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
            The report's scene is the one that ended the wait. Exits 1 at --timeout.
            """)

    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var change: ChangeOptions
    @OptionGroup var vision: VisionOptions

    @Option(help: "Text to wait for, matched loosely.")
    var text: String?

    @Flag(help: "Wait until --text is no longer on the screen.")
    var gone = false

    @Option(help: "The lowest fuzzy text score that counts as a match, from 0 to 1.")
    var minimumScore: Double?

    @Option(help: "Seconds to wait before failing.")
    var timeout: Double?

    private var wait: ScreenWait {
        var wait = ScreenWait(text: text, gone: gone)
        if let minimumScore { wait.minimumScore = minimumScore }
        if let quiet = change.quiet { wait.quiet = quiet }
        if let longest = change.longest { wait.longest = longest }
        if let timeout { wait.timeout = timeout }
        wait.reading = vision.reading
        return wait
    }

    func validate() throws { try checked(wait.validate) }

    func run() throws { try runScreenStep([Step(.waitScreen(wait))], execution, overlay: nil) }
}
