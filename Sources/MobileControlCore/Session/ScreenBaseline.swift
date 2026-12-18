import CoreGraphics
import Foundation
import ImageIO
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers

extension ScreenSteps {
    /// Takes screenshots until one matches the baseline outside the masks,
    /// or the timeout passes. A missing baseline fails at once, and the
    /// screen becomes the baseline. A failure writes the screen as the
    /// step's actual image, and the diff image when the sizes agree. The
    /// baseline records the masks it was written with, and the comparison
    /// leaves out those and the current ones, so a mask that moved since
    /// does not fail the step. When
    /// the run updates baselines, a failure rewrites the baseline instead,
    /// and the step passes.
    func assertScreen(_ assertion: ScreenAssertion) throws -> (output: Output, failure: String?) {
        let baselineFile = URL(fileURLWithPath: assertion.path)
        let baseline =
            FileManager.default.fileExists(atPath: assertion.path) ? try BaselineFile.read(baselineFile) : nil
        let deadline = Date().addingTimeInterval(assertion.timeout)
        var attempt: ScreenAttempt
        repeat {
            attempt = try screenAttempt(assertion, against: baseline)
        } while baseline != nil && attempt.failure != nil && Date() < deadline
        var output = BaselineComparison(baseline: assertion.path, masked: attempt.masks.count)
        if let difference = attempt.difference {
            output.difference = difference.share
            output.differingPixels = difference.differingPixels
            output.comparedPixels = difference.comparedPixels
        }
        guard let failure = attempt.failure else { return (.screenCompared(output), nil) }
        if baseline == nil || updatesBaselines {
            try FileManager.default.createDirectory(
                at: baselineFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BaselineFile.encoded(attempt.screen, masks: attempt.masks).write(to: baselineFile)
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
    private func screenAttempt(_ assertion: ScreenAssertion, against baseline: BaselineFile?) throws -> ScreenAttempt {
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
                screen: screen, masks: masks, difference: nil, failure: "no baseline at \(assertion.path)")
        }
        if let failure = Self.sizeMismatch(baseline: baseline.image, screen: screen) {
            return ScreenAttempt(screen: screen, masks: masks, difference: nil, failure: failure)
        }
        let difference = try ScreenDifference.between(baseline.image, screen, masks: masks + baseline.masks)
        let failure =
            difference.share > assertion.maximumDifference
            ? String(
                format: "the screen differs from the baseline in %.2f%% of its pixels (%d of %d), above %.2f%%",
                difference.share * 100, difference.differingPixels, difference.comparedPixels,
                assertion.maximumDifference * 100) : nil
        return ScreenAttempt(screen: screen, masks: masks, difference: difference, failure: failure)
    }

    /// The masks' frames in the screenshot's pixels. The selectors' elements
    /// come from a tree read after the screenshot.
    private func maskFrames(_ assertion: ScreenAssertion, scale: Double, in image: CGImage) throws -> [Frame] {
        var tree: ElementNode?
        return try Self.maskFrames(assertion.mask, space: assertion.space, scale: scale, in: image) {
            if let tree { return tree }
            let result = try runner(Step(.tree(maxDepth: nil)))
            guard result.status == .ok, case .tree(let node)? = result.output else {
                throw MobileControlError.message("cannot read the tree for the masks: \(result.error ?? "no tree")")
            }
            tree = node
            return node
        }
    }

    /// The frames of masks in image's pixels: regions in space, and the
    /// elements of the selectors in tree, which runs only for a selector.
    static func maskFrames(
        _ masks: [ScreenMask], space: CoordinateSpace, scale: Double, in image: CGImage,
        tree: () throws -> ElementNode
    ) throws -> [Frame] {
        try masks.flatMap { mask -> [Frame] in
            switch mask {
            case .region(let region): return [pixels(region, space, scale: scale, in: image)]
            case .element(let selector):
                let elements =
                    selector.index != nil || selector.ref != nil
                    ? [selector.match(in: try tree())].compactMap { $0 } : selector.matches(in: try tree())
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
    /// The current masks' frames in the screenshot's pixels.
    let masks: [Frame]
    let difference: ScreenDifference?
    let failure: String?
}

/// A baseline PNG and the masks filled in it, in its pixels. The PNG's
/// description holds the masks.
private struct BaselineFile {
    private struct Masks: Codable {
        let mobileControlMasks: [Frame]
    }

    let image: CGImage
    let masks: [Frame]

    static func read(_ url: URL) throws -> BaselineFile {
        let image = try ScreenImage.upright(at: url)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any],
            let description = png[kCGImagePropertyPNGDescription] as? String
        else { return BaselineFile(image: image, masks: []) }
        do {
            return BaselineFile(
                image: image,
                masks: try JSONDecoder().decode(Masks.self, from: Data(description.utf8)).mobileControlMasks)
        } catch is DecodingError {
            // A PNG that mobile-control did not write can carry its own description.
            return BaselineFile(image: image, masks: [])
        }
    }

    static func encoded(_ image: CGImage, masks: [Frame]) throws -> Data {
        let description = String(decoding: try JSONEncoder().encode(Masks(mobileControlMasks: masks)), as: UTF8.self)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw MobileControlError.message("cannot encode the baseline as PNG") }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: description]] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MobileControlError.message("cannot encode the baseline as PNG")
        }
        return output as Data
    }
}
