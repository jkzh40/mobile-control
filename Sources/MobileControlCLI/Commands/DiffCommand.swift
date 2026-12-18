import ArgumentParser
import Foundation
import MobileControlCore
import MobileControlKit

struct DiffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diff", abstract: "Compare two runs of a plan, step by step: trees and screenshots.",
        discussion: """
            Reads two run directories that run --screenshot-each wrote, and matches their steps by id. A step \
            changed when its tree gained, lost or changed an element, or when more of its screenshot than \
            --maximum-difference differs outside the masks. Elements match by identifier, then by type and \
            label. Writes both screenshots and the diff image of each changed step, and diff.md, into --output. \
            Prints the report. Exits 0 when nothing changed, 1 when a step changed or only one run has it, and 2 \
            when it cannot compare the runs.
            """)

    @Argument(help: "The directory of run A, such as the base build's.")
    var runA: String

    @Argument(help: "The directory of run B, such as the change's.")
    var runB: String

    @Option(help: "The directory to write into: empty or new.")
    var output = RunDiff.defaultOutput

    @Option(
        help: ArgumentHelp(
            "A part of the screen to leave out, as an assertScreen mask: {\"region\": {...}} or {\"selector\": {...}}.",
            valueName: "json"))
    var mask: [String] = []

    @Option(help: "points, pixels or normalized: what the masks' regions are in.")
    var space: CoordinateSpace = .points

    @Option(help: "The share of a screenshot's pixels that may differ, from 0 to 1.")
    var maximumDifference = ScreenAssertion.defaultMaximumDifference

    @Option(help: "Points an element's frame may move or resize without a change.")
    var frameTolerance = TreeDiff.defaultFrameTolerance

    func validate() throws {
        do {
            try differ().validate()
        } catch let error as MobileControlError {
            throw ValidationError(error.localizedDescription)
        }
    }

    private func differ() throws -> RunDiff {
        var differ = RunDiff()
        differ.masks = try mask.map { text in
            do {
                return try JSONDecoder().decode(ScreenMask.self, from: Data(text.utf8))
            } catch let error as DecodingError {
                throw ValidationError("--mask \(text): \(error.explanation)")
            }
        }
        differ.space = space
        differ.maximumDifference = maximumDifference
        differ.frameTolerance = frameTolerance
        return differ
    }

    /// Exit 1 means the runs differ, so a run that cannot compare exits 2,
    /// as diff(1) does.
    static let troubleExitCode = ExitCode(2)

    func run() throws {
        let report: RunDiffReport
        do {
            report = try differ().compare(absolute(runA), absolute(runB), into: absolute(output))
            try printJSON(report)
        } catch {
            FileHandle.standardError.write(Data("Error: \(Self.message(for: error))\n".utf8))
            throw Self.troubleExitCode
        }
        if report.differs { throw ExitCode.failure }
    }
}
