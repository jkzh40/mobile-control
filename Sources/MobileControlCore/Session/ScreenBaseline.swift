import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers

extension ScreenSteps {
    /// Takes screenshots until one matches the baseline outside the masks,
    /// or the timeout passes. A missing baseline fails at once, and the
    /// screen becomes the baseline. A failure writes the screen as the
    /// step's actual image, and the diff image when the sizes agree. When
    /// the run updates baselines, a failure rewrites the baseline instead,
    /// and the step passes.
    func assertScreen(_ assertion: ScreenAssertion) throws -> (output: Output, failure: String?) {
        let baselineFile = URL(fileURLWithPath: assertion.path)
        let baseline =
            FileManager.default.fileExists(atPath: assertion.path) ? try ScreenImage.upright(at: baselineFile) : nil
        let deadline = Date().addingTimeInterval(assertion.timeout)
        var attempt: ScreenAttempt
        repeat {
            attempt = try screenAttempt(assertion, against: baseline)
        } while baseline != nil && attempt.failure != nil && Date() < deadline
        var output = BaselineComparison(baseline: assertion.path, masked: attempt.masked)
        if let difference = attempt.difference {
            output.difference = difference.share
            output.differingPixels = difference.differingPixels
            output.comparedPixels = difference.comparedPixels
        }
        guard let failure = attempt.failure else { return (.screenCompared(output), nil) }
        if baseline == nil || updatesBaselines {
            try FileManager.default.createDirectory(
                at: baselineFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ScreenImage.encoded(attempt.screen, as: .png).write(to: baselineFile)
            output.wroteBaseline = true
            if baseline != nil { return (.screenCompared(output), nil) }
            return (
                .screenCompared(output),
                "\(failure): wrote the screen as the baseline; check it and run the plan again"
            )
        }
        let actual = file("-actual.png")
        try ScreenImage.encoded(attempt.screen, as: .png).write(to: actual)
        output.actual = actual.path
        var files = "actual \(actual.path)"
        if let difference = attempt.difference {
            let diff = file("-diff.png")
            try ScreenImage.encoded(difference.image, as: .png).write(to: diff)
            output.diff = diff.path
            files += ", diff \(diff.path)"
        }
        return (.screenCompared(output), "\(failure): \(files)")
    }

    /// One screenshot with the masks filled, and how it compares with the
    /// baseline.
    private func screenAttempt(_ assertion: ScreenAssertion, against baseline: CGImage?) throws -> ScreenAttempt {
        let result = try runner(Step(.screenshot))
        guard result.status == .ok, case .artifact(let artifact)? = result.output, let data = artifact.data else {
            throw MobileControlError.message("the screenshot failed: \(result.error ?? "no image")")
        }
        let image = try ScreenImage.upright(data)
        let scale = artifact.scale ?? 1
        let masks = try maskFrames(assertion, scale: scale, in: image)
        let screen = try ScreenImage.covering(image, masks)
        guard let baseline else {
            return ScreenAttempt(
                screen: screen, masked: masks.count, difference: nil, failure: "no baseline at \(assertion.path)")
        }
        if let failure = Self.sizeMismatch(baseline: baseline, screen: screen) {
            return ScreenAttempt(screen: screen, masked: masks.count, difference: nil, failure: failure)
        }
        let difference = try ScreenDifference.between(baseline, screen, masks: masks)
        let failure =
            difference.share > assertion.maximumDifference
            ? String(
                format: "the screen differs from the baseline in %.2f%% of its pixels (%d of %d), above %.2f%%",
                difference.share * 100, difference.differingPixels, difference.comparedPixels,
                assertion.maximumDifference * 100) : nil
        return ScreenAttempt(screen: screen, masked: masks.count, difference: difference, failure: failure)
    }

    /// The masks' frames in the screenshot's pixels. The selectors' elements
    /// come from a tree read after the screenshot.
    private func maskFrames(_ assertion: ScreenAssertion, scale: Double, in image: CGImage) throws -> [Frame] {
        var tree: ElementNode?
        func read() throws -> ElementNode {
            if let tree { return tree }
            let result = try runner(Step(.tree(maxDepth: nil)))
            guard result.status == .ok, case .tree(let node)? = result.output else {
                throw MobileControlError.message("cannot read the tree for the masks: \(result.error ?? "no tree")")
            }
            tree = node
            return node
        }
        return try assertion.mask.flatMap { mask -> [Frame] in
            switch mask {
            case .region(let region): return [Self.pixels(region, assertion.space, scale: scale, in: image)]
            case .element(let selector):
                let elements =
                    selector.index != nil || selector.ref != nil
                    ? [selector.match(in: try read())].compactMap { $0 } : selector.matches(in: try read())
                return elements.map { $0.frame.scaled(by: scale) }
            }
        }
    }

    /// Why a baseline of another size cannot be compared: both sizes, with
    /// their orientations.
    static func sizeMismatch(baseline: CGImage, screen: CGImage) -> String? {
        guard baseline.width != screen.width || baseline.height != screen.height else { return nil }
        func size(_ image: CGImage) -> String {
            "\(image.width)x\(image.height) pixels (\(image.width > image.height ? "landscape" : "portrait"))"
        }
        return "the baseline is \(size(baseline)), the screen \(size(screen))"
    }
}

private struct ScreenAttempt {
    /// The screenshot, upright, with the masks filled.
    let screen: CGImage
    let masked: Int
    let difference: ScreenDifference?
    let failure: String?
}
