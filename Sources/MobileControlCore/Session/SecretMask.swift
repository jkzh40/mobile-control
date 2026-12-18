import CoreGraphics
import Foundation
import MobileControlKit
import MobileVision
import UniformTypeIdentifiers

/// Hides secret values in a screenshot: it fills the frame of each element
/// whose text holds one. Text that no element holds, such as text drawn in a
/// game or a web canvas, stays.
enum SecretMask {
    /// The frames, in points, of the elements in tree whose identifier,
    /// label, title, value or placeholder holds one of values.
    static func frames(in tree: ElementNode, holding values: [String]) -> [Frame] {
        let texts = [tree.identifier, tree.label, tree.title, tree.value, tree.placeholder].compactMap { $0 }
        let holds = texts.contains { text in values.contains { text.contains($0) } }
        return (holds ? [tree.frame] : []) + (tree.children ?? []).flatMap { frames(in: $0, holding: values) }
    }

    /// The screenshot, decoded upright, with frames in points filled black,
    /// encoded upright as type. scale is the screenshot's pixels per point.
    static func image(_ data: Data, covering frames: [Frame], scale: Double, as type: UTType) throws -> Data {
        try ScreenImage.encoded(
            ScreenImage.covering(ScreenImage.upright(data), frames.map { $0.scaled(by: scale) }), as: type)
    }
}
