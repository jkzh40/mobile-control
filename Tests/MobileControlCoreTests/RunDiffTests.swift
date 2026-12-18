import CoreGraphics
import MobileControlKit
import MobileVision
import XCTest

@testable import MobileControlCore

/// Tree diffs over trees recorded in Settings on an iPhone 17 Pro simulator,
/// iOS 27.0, and run diffs over written captures.
final class RunDiffTests: XCTestCase {
    private func recorded(_ name: String) throws -> ElementNode {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/settings-\(name).json")
        return try JSONDecoder().decode(ElementNode.self, from: Data(contentsOf: file))
    }

    /// Each node of tree, changed by change.
    private func changing(_ tree: ElementNode, _ change: (inout ElementNode) -> Void) -> ElementNode {
        var node = tree
        change(&node)
        node.children = node.children?.map { changing($0, change) }
        return node
    }

    private func removing(_ identifier: String, from tree: ElementNode) -> ElementNode {
        var node = tree
        node.children = node.children?.filter { $0.identifier != identifier }.map { removing(identifier, from: $0) }
        return node
    }

    /// Fails when the tolerance stops applying to frames, or applies beyond them.
    func testAFrameChangesOnlyBeyondTheTolerance() throws {
        let root = try recorded("root")
        let nudged = changing(root) { $0.frame.y += 1.4 }
        let moved = changing(root) { $0.frame.y += 3 }

        XCTAssertTrue(TreeDiff(from: root, to: nudged).isEmpty)
        let diff = TreeDiff(from: root, to: moved)
        XCTAssertEqual(diff.changed.count, CompactTree.entries(root).entries.count)
        XCTAssertEqual(diff.added, [])
        XCTAssertEqual(diff.removed, [])
    }

    /// Fails when elements match by label first: a relabelled row would show
    /// as one removed and one added.
    func testAnIdentifierMatchesAnElementWhoseLabelChanged() throws {
        let root = try recorded("root")
        let renamed = changing(root) { if $0.label == "General" { $0.label = "Allgemein" } }

        let diff = TreeDiff(from: root, to: renamed)

        XCTAssertEqual(diff.changed, [#"button "Allgemein" #com.apple.settings.general: label "General"→"Allgemein""#])
        XCTAssertEqual(diff.added, [])
        XCTAssertEqual(diff.removed, [])
    }

    /// Fails when elements match by position, or when a row's chevron, whose
    /// identifier every row repeats, matches another row's: the rows and
    /// chevrons after the removed row would change.
    func testARemovedRowLeavesTheOthersMatched() throws {
        let root = try recorded("root")
        let withoutCamera = removing("com.apple.settings.camera", from: root)

        let diff = TreeDiff(from: root, to: withoutCamera)

        XCTAssertEqual(
            diff.removed,
            [#"button "Camera" #com.apple.settings.camera @16,588,370x52"#, "image #chevron.forward @361,608,7x12"])
        XCTAssertEqual(diff.added, [])
        XCTAssertEqual(diff.changed, [])
        XCTAssertEqual(TreeDiff(from: withoutCamera, to: root).added, diff.removed)
    }

    /// Fails when elements without an identifier stop matching by type and label.
    func testAnElementWithoutIdentifierMatchesByTypeAndLabel() throws {
        let root = try recorded("root")
        let scrolled = changing(root) { if $0.label.hasPrefix("Vertical scroll bar") { $0.value = "50%" } }

        let diff = TreeDiff(from: root, to: scrolled)

        XCTAssertEqual(diff.changed.count, 2)
        XCTAssertTrue(diff.changed.allSatisfy { $0.hasSuffix(#"value "0%"→"50%""#) }, "\(diff.changed)")
        XCTAssertEqual(diff.added, [])
    }

    /// Fails when steps match by position, when a mask stops covering both
    /// screenshots, or when an unchanged step writes images.
    func testARunDiffReportsTheStepsWhoseScreenChanged() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "run-diff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = try recorded("root")
        let plain = try image { _, _ in 200 }
        let banner = try image { _, y in y < 10 ? 0 : 200 }
        let corner = try image { x, y in x < 4 && y < 4 ? 0 : 200 }
        try write(
            [("01-open", plain), ("02-banner", plain), ("03-clock", plain), ("04-extra", plain)], tree: tree,
            into: root.appending(path: "a"))
        // B skips 01-open, an optional step, so its steps sit one position earlier.
        try write(
            [("01-banner", banner), ("02-clock", corner)], tree: tree, into: root.appending(path: "b"),
            ids: ["banner", "clock"])
        try write([("00-open", plain)], tree: tree, into: root.appending(path: "b"), ids: ["open"])
        var differ = RunDiff()
        differ.masks = [.region(Frame(x: 0, y: 0, width: 2, height: 2))]

        let report = try differ.compare(
            root.appending(path: "a"), root.appending(path: "b"), into: root.appending(path: "diff"))

        XCTAssertEqual(report.changed.map(\.id), ["banner"])
        XCTAssertEqual(report.unchanged, ["open", "clock"])
        XCTAssertEqual(report.onlyInA, ["extra"])
        XCTAssertEqual(report.onlyInB, [])
        // The banner's 200 pixels less the 16 under the mask.
        XCTAssertEqual(report.changed.first?.screen?.differingPixels, 184)
        XCTAssertNil(report.changed.first?.tree)
        let written = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "diff").path).sorted()
        XCTAssertEqual(written, ["02-banner-a.png", "02-banner-b.png", "02-banner-diff.png", "diff.md"])
        let markdown = try String(contentsOf: URL(fileURLWithPath: report.markdown), encoding: .utf8)
        XCTAssertTrue(markdown.contains("## banner"))
        XCTAssertTrue(markdown.contains(#"src="02-banner-diff.png""#))
    }

    /// Captures named name, with ids from the names unless given.
    private func write(
        _ steps: [(name: String, image: CGImage)], tree: ElementNode, into directory: URL, ids: [String]? = nil
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (index, step) in steps.enumerated() {
            let id = ids?[index] ?? String(step.name.drop { $0 != "-" }.dropFirst())
            let screenshot = step.name + "-after.png"
            try ScreenImage.encoded(step.image, as: .png).write(to: directory.appending(path: screenshot))
            try JSONEncoder().encode(StepCapture(id: id, screenshot: screenshot, scale: 2, tree: tree))
                .write(to: directory.appending(path: step.name + "-after.json"))
        }
    }

    /// A 20 by 100 grey image.
    private func image(_ grey: (Int, Int) -> UInt8) throws -> CGImage {
        let width = 20
        let height = 100
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = grey(x, y)
                bytes.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 3, with: [value, value, value])
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
