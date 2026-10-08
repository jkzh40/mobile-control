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

    @Flag(help: "Skip contour-based icon candidates.")
    var noIcons = false

    func validate() throws {
        guard (0...1).contains(minimumTextHeight) else {
            throw ValidationError("--minimum-text-height runs from 0 to 1")
        }
    }

    var analyzer: MobileVisionAnalyzer {
        MobileVisionAnalyzer(
            configuration: MobileVisionConfiguration(
                recognitionLevel: fast ? .fast : .accurate, recognitionLanguages: languages,
                minimumTextHeight: minimumTextHeight, detectsControls: !noControls, detectsIcons: !noIcons))
    }
}

/// Takes a screenshot and returns its file.
private func capture(_ target: TargetOptions, _ execution: ExecutionOptions) throws -> URL {
    let report = try execution.execute(target.steps(.screenshot))
    guard report.succeeded, case .artifact(let artifact) = report.results.last?.output, let path = artifact.path else {
        try printJSON(report)
        throw ExitCode.failure
    }
    return URL(fileURLWithPath: path)
}

struct SeeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "see", abstract: "Read the screen with Apple Vision: text, controls and icons, with frames.")

    @OptionGroup var target: TargetOptions
    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var vision: VisionOptions

    func run() throws { try printJSON(try vision.analyzer.analyze(imageAt: capture(target, execution))) }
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

    @OptionGroup var execution: ExecutionOptions
    @OptionGroup var vision: VisionOptions

    func validate() throws {
        guard text?.isEmpty == false || reference?.isEmpty == false else {
            throw ValidationError("find needs --text, --reference or both")
        }
        guard limit > 0 else { throw ValidationError("--limit must be above 0") }
        guard (0...1).contains(minimumScore) else { throw ValidationError("--minimum-score runs from 0 to 1") }
    }

    func run() throws {
        let screen = try capture(target, execution)
        let analyzer = vision.analyzer
        let result = try analyzer.find(
            query: text, referenceImageAt: reference.map(absolute), in: try analyzer.analyze(imageAt: screen),
            screenshotAt: screen, minimumTextScore: minimumScore, limit: limit)
        try printJSON(result)
    }
}
