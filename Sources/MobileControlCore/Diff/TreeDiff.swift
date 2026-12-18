import Foundation
import MobileControlKit

/// How one step's tree in run B differs from its tree in run A, element by
/// element, over the elements a compact tree shows.
///
/// An element of A matches the element of B with its identifier, else the
/// one with its type and label, in tree order. Each match is sought first
/// among the elements under ancestors with the same identifiers, since rows
/// repeat their children's identifiers, then anywhere. Elements without a
/// match are removed from A or added in B. A matched pair reports its
/// attribute changes, frames beyond frameTolerance points.
public struct TreeDiff: Codable, Sendable, Equatable {
    /// Frames round to whole points, and a layout can shift by a point
    /// between runs without a visible change.
    public static let defaultFrameTolerance = 2

    /// The line of each element only in B.
    public var added: [String] = []
    /// The line of each element only in A.
    public var removed: [String] = []
    /// The identity of each matched element whose attributes differ, and
    /// its changes, such as `switch "Wi-Fi": value "1"→"0"`.
    public var changed: [String] = []

    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

    public init(from a: ElementNode, to b: ElementNode, frameTolerance: Int = defaultFrameTolerance) {
        self.init(
            from: CompactTree.entries(a).entries, to: CompactTree.entries(b).entries, frameTolerance: frameTolerance)
    }

    public init(from a: [CompactTree.Entry], to b: [CompactTree.Entry], frameTolerance: Int = defaultFrameTolerance) {
        // Refs number one reading of one tree, so they differ between runs.
        let a = a.map(Self.withoutRef)
        let b = b.map(Self.withoutRef)
        let ancestorsA = Self.identifiedAncestors(a)
        let ancestorsB = Self.identifiedAncestors(b)
        var partner = [Int?](repeating: nil, count: b.count)
        var matchedA = Set<Int>()
        func pair(by key: (CompactTree.Entry, _ ancestors: String) -> String?) {
            var waiting: [String: [Int]] = [:]
            for index in a.indices where !matchedA.contains(index) {
                if let key = key(a[index], ancestorsA[index]) { waiting[key, default: []].append(index) }
            }
            for index in b.indices where partner[index] == nil {
                guard let key = key(b[index], ancestorsB[index]), let first = waiting[key]?.first else { continue }
                waiting[key]?.removeFirst()
                partner[index] = first
                matchedA.insert(first)
            }
        }
        pair { entry, ancestors in entry.identifier.isEmpty ? nil : ancestors + "#" + entry.identifier }
        pair { entry, ancestors in ancestors + " " + entry.type + " " + entry.label }
        pair { entry, _ in entry.identifier.isEmpty ? nil : entry.identifier }
        pair { entry, _ in entry.type + " " + entry.label }
        removed = a.indices.filter { !matchedA.contains($0) }.map { a[$0].line }
        for (index, entry) in b.enumerated() {
            guard let match = partner[index] else {
                added.append(entry.line)
                continue
            }
            let differences = CompactTree.differences(from: a[match], to: entry, frameTolerance: frameTolerance)
            if !differences.isEmpty { changed.append(entry.identity + ": " + differences.joined(separator: ", ")) }
        }
    }

    /// The identifiers of each entry's shown ancestors that have one, outermost first.
    private static func identifiedAncestors(_ entries: [CompactTree.Entry]) -> [String] {
        var open: [(depth: Int, identifier: String)] = []
        return entries.map { entry in
            while let last = open.last, last.depth >= entry.depth { open.removeLast() }
            let ancestors = open.map(\.identifier).filter { !$0.isEmpty }.joined(separator: "/")
            open.append((entry.depth, entry.identifier))
            return ancestors
        }
    }

    private static func withoutRef(_ entry: CompactTree.Entry) -> CompactTree.Entry {
        var entry = entry
        entry.ref = nil
        return entry
    }
}
