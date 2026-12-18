import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision

/// Compares two runs of one plan, played with screenshot-each, step by
/// step: each step's tree and its screenshot outside the masks.
public struct RunDiff: Sendable {
    public static let defaultOutput = "diff"

    public var masks: [ScreenMask] = []
    /// The space of the masks' regions.
    public var space: CoordinateSpace = .points
    /// The share of pixels that may differ before a step's screen counts as changed.
    public var maximumDifference = ScreenAssertion.defaultMaximumDifference
    public var frameTolerance = TreeDiff.defaultFrameTolerance

    public init() {}

    public func validate() throws {
        guard (0...1).contains(maximumDifference) else {
            throw MobileControlError.message("the maximum difference runs from 0 to 1")
        }
        guard frameTolerance >= 0 else { throw MobileControlError.message("the frame tolerance must not be negative") }
        for mask in masks {
            switch mask {
            case .region(let region) where region.width <= 0 || region.height <= 0:
                throw MobileControlError.message("a mask's region needs a width and a height")
            case .region: break
            case .element(let selector) where selector.ref != nil:
                throw MobileControlError.message("a mask's ref names an element of one tree: select it by its fields")
            case .element: break
            }
        }
    }

    /// Compares run b with run a, matching steps by id, and writes both
    /// screenshots and the diff image of each changed step, and diff.md,
    /// into output, which must be empty or new.
    public func compare(_ a: URL, _ b: URL, into output: URL) throws -> RunDiffReport {
        try validate()
        let runA = try StepCapture.read(in: a)
        let runB = try StepCapture.read(in: b)
        for (run, captures) in [(a, runA), (b, runB)] where captures.isEmpty {
            throw MobileControlError.message(
                "\(run.path) has no step captures: play the plan with run --screenshot-each")
        }
        let files = FileManager.default
        if files.fileExists(atPath: output.path), !(try files.contentsOfDirectory(atPath: output.path)).isEmpty {
            throw MobileControlError.message("\(output.path) is not empty: give an empty or new directory")
        }
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        let byIdB = Dictionary(runB.map { ($0.capture.id, $0) }) { first, _ in first }
        let idsA = Set(runA.map(\.capture.id))
        var report = RunDiffReport(
            a: a.path, b: b.path, output: output.path, markdown: output.appending(path: "diff.md").path,
            maximumDifference: maximumDifference)
        for (name, capture) in runA {
            guard let (_, other) = byIdB[capture.id] else {
                report.onlyInA.append(capture.id)
                continue
            }
            report.compared += 1
            let step = try compare(capture, in: a, with: other, in: b, name: name, into: output)
            if step.changed { report.changed.append(step) } else { report.unchanged.append(capture.id) }
        }
        report.onlyInB = runB.map(\.capture.id).filter { !idsA.contains($0) }
        try Data(report.markdownText().utf8).write(to: URL(fileURLWithPath: report.markdown))
        return report
    }

    private func compare(
        _ a: StepCapture, in runA: URL, with b: StepCapture, in runB: URL, name: String, into output: URL
    ) throws -> StepDiff {
        var step = StepDiff(id: a.id)
        if let treeA = a.tree, let treeB = b.tree {
            let tree = TreeDiff(from: treeA, to: treeB, frameTolerance: frameTolerance)
            if !tree.isEmpty { step.tree = tree }
        } else {
            step.treeMissing = [a.tree == nil ? "a" : nil, b.tree == nil ? "b" : nil].compactMap { $0 }
        }
        let imageA = try ScreenImage.upright(at: runA.appending(path: a.screenshot))
        let imageB = try ScreenImage.upright(at: runB.appending(path: b.screenshot))
        let masksA = try frames(of: a, on: imageA)
        let masksB = try frames(of: b, on: imageB)
        let screenA = try ScreenImage.covering(imageA, masksA)
        let screenB = try ScreenImage.covering(imageB, masksB)
        var difference: ScreenDifference?
        if screenA.width != screenB.width || screenA.height != screenB.height {
            step.sizeMismatch = "a's screen is \(Self.size(screenA)), b's \(Self.size(screenB))"
        } else {
            let compared = try ScreenDifference.between(screenA, screenB, masks: masksA + masksB)
            step.screen = ScreenChange(
                difference: compared.share, differingPixels: compared.differingPixels,
                comparedPixels: compared.comparedPixels)
            step.screenChanged = compared.share > maximumDifference
            difference = compared
        }
        guard step.changed else { return step }
        func write(_ image: CGImage, _ suffix: String) throws -> String {
            let file = output.appending(path: "\(name)-\(suffix).png")
            try ScreenImage.encoded(image, as: .png).write(to: file)
            return file.lastPathComponent
        }
        step.images = StepImages(
            a: try write(screenA, "a"), b: try write(screenB, "b"),
            diff: try difference.map { try write($0.image, "diff") })
        return step
    }

    private static func size(_ image: CGImage) -> String {
        "\(image.width)x\(image.height) pixels (\(image.width > image.height ? "landscape" : "portrait"))"
    }

    private func frames(of capture: StepCapture, on image: CGImage) throws -> [Frame] {
        try ScreenSteps.maskFrames(masks, space: space, scale: capture.scale, in: image) {
            guard let tree = capture.tree else {
                throw MobileControlError.message(
                    "\(capture.id) has no tree, so a mask's selector cannot find its elements")
            }
            return tree
        }
    }
}

/// What diff found: the steps whose screen changed, and the steps only one
/// run played.
public struct RunDiffReport: Codable, Sendable {
    public var a: String
    public var b: String
    public var output: String
    public var markdown: String
    /// The share of pixels a step's screen may differ before it counts as changed.
    public var maximumDifference: Double
    /// The steps both runs captured.
    public var compared = 0
    public var changed: [StepDiff] = []
    public var unchanged: [String] = []
    public var onlyInA: [String] = []
    public var onlyInB: [String] = []

    public var differs: Bool { !changed.isEmpty || !onlyInA.isEmpty || !onlyInB.isEmpty }

    init(a: String, b: String, output: String, markdown: String, maximumDifference: Double) {
        self.a = a
        self.b = b
        self.output = output
        self.markdown = markdown
        self.maximumDifference = maximumDifference
    }

    /// A page for a pull request comment: a section per changed step with
    /// its tree changes and both screenshots and the diff image, by their
    /// file names beside the page.
    func markdownText() -> String {
        var lines = [
            "# Screen diff", "", "- A: `\(a)`", "- B: `\(b)`",
            "- \(changed.count) of \(compared) steps changed",
        ]
        if !onlyInA.isEmpty { lines.append("- Only in A: " + onlyInA.map { "`\($0)`" }.joined(separator: ", ")) }
        if !onlyInB.isEmpty { lines.append("- Only in B: " + onlyInB.map { "`\($0)`" }.joined(separator: ", ")) }
        for step in changed {
            lines += ["", "## \(step.id)", ""]
            if let screen = step.screen {
                lines.append(
                    String(
                        format: "Screen: %.2f%% of the pixels differ (%d of %d).", screen.difference * 100,
                        screen.differingPixels, screen.comparedPixels))
            }
            if let mismatch = step.sizeMismatch { lines.append("Screen: \(mismatch).") }
            if let tree = step.tree {
                lines += ["", "Tree:", ""]
                lines += tree.added.map { "- added `\($0)`" }
                lines += tree.removed.map { "- removed `\($0)`" }
                lines += tree.changed.map { "- changed `\($0)`" }
            }
            if let images = step.images {
                let diff = images.diff.map { "<img width=\"300\" alt=\"Difference\" src=\"\($0)\">" } ?? "—"
                lines += [
                    "", "| A | B | Difference |", "| --- | --- | --- |",
                    "| <img width=\"300\" alt=\"A\" src=\"\(images.a)\"> | <img width=\"300\" alt=\"B\" src=\"\(images.b)\"> | \(diff) |",
                ]
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// How one step's screen differs between the runs.
public struct StepDiff: Codable, Sendable, Equatable {
    public var id: String
    /// Nil when the trees agree or one is missing.
    public var tree: TreeDiff?
    /// The runs whose capture has no tree.
    public var treeMissing: [String]?
    /// Nil when the screenshots' sizes differ.
    public var screen: ScreenChange?
    public var sizeMismatch: String?
    /// The files written for a changed step, in the output directory.
    public var images: StepImages?
    /// Whether more of the screen differs than the report's maximumDifference allows.
    public var screenChanged = false

    init(id: String) { self.id = id }

    var changed: Bool { tree != nil || sizeMismatch != nil || screenChanged }
}

public struct ScreenChange: Codable, Sendable, Equatable {
    public var difference: Double
    public var differingPixels: Int
    public var comparedPixels: Int
}

public struct StepImages: Codable, Sendable, Equatable {
    public var a: String
    public var b: String
    public var diff: String?
}
