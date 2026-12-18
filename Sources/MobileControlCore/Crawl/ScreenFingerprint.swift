import CoreGraphics
import Foundation
import MobileControlKit

/// What tells one screen of an app from another while its content changes:
/// its titles, its structure and its look in small.
///
/// The structure holds each element on the screen that the compact tree
/// shows and that has an identifier or takes input, as its type and
/// identifier. It leaves out labels, values, frames, texts without an
/// identifier, and how often an element repeats, which a feed, a clock or a
/// list's length changes. It also leaves out an element that crosses the
/// screen's left or right edge, with its descendants: a carousel's, or a
/// screen's that slid away and stays in the tree for a moment.
public struct ScreenFingerprint: Sendable, Equatable {
    /// The navigation bars' identifiers, which UIKit and SwiftUI set to the
    /// screens' titles, sorted. Two screens with other titles differ.
    public let titles: [String]
    /// `type#identifier` per element, or the type alone without an identifier.
    public let structure: Set<String>
    public let signature: FrameSignature

    /// The least share of structure lines two screens have in common, of
    /// all their lines. A row that shows for a while, such as Settings'
    /// "Optimizing Search and Siri", changes one line of twenty.
    static let sameStructure = 0.8
    /// The largest mean grey difference, from 0 to 255, between two looks
    /// of one screen. A changed text or a scrolled row stays under it. An
    /// image that fills the screen, or another appearance, passes it.
    static let sameLook = 24.0

    public init(tree: ElementNode, signature: FrameSignature) {
        let entries = Self.visibleEntries(tree)
        titles = Self.titles(in: entries)
        structure = Set(
            entries.filter { !$0.identifier.isEmpty || CompactTree.interactiveTypes.contains($0.type) }.map {
                $0.identifier.isEmpty ? $0.type : "\($0.type)#\($0.identifier)"
            })
        self.signature = signature
    }

    /// The titles of the screen tree shows.
    public static func titles(of tree: ElementNode) -> [String] { titles(in: visibleEntries(tree)) }

    private static func titles(in entries: [CompactTree.Entry]) -> [String] {
        entries.filter { $0.type == ElementTypeName.navigationBar.rawValue && !$0.identifier.isEmpty }
            .map(\.identifier).sorted()
    }

    private static func visibleEntries(_ tree: ElementNode) -> [CompactTree.Entry] {
        var visible = tree
        visible.children = tree.children?.compactMap { onScreen($0, within: tree.frame) }
        return CompactTree.entries(visible).entries
    }

    /// The fingerprint of a tree and of the screenshot taken with it.
    public init(tree: ElementNode, screenshot: CGImage) {
        self.init(
            tree: tree,
            signature: FrameSignature(
                pixels: FrameSignature.pixels(of: screenshot),
                orientation: screenshot.width > screenshot.height ? .landscapeLeft : .portrait))
    }

    /// node without the elements off the screen or across its left or
    /// right edge. Nil when node itself is. An empty frame tells nothing.
    static func onScreen(_ node: ElementNode, within screen: Frame) -> ElementNode? {
        let frame = node.frame
        let empty = frame.width <= 0 || frame.height <= 0
        guard
            empty
                || (frame.x >= screen.x && frame.x + frame.width <= screen.x + screen.width
                    && frame.y < screen.y + screen.height && frame.y + frame.height > screen.y)
        else { return nil }
        var kept = node
        kept.children = node.children?.compactMap { onScreen($0, within: screen) }
        return kept
    }

    public func matches(_ other: ScreenFingerprint) -> Bool {
        guard titles == other.titles else { return false }
        let union = structure.union(other.structure).count
        let shared = union == 0 ? 1 : Double(structure.intersection(other.structure).count) / Double(union)
        let change = signature.change(from: other.signature)
        return shared >= Self.sameStructure && !change.turned && change.mean <= Self.sameLook
    }
}
